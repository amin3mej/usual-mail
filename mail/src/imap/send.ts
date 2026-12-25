/**
 * Sending through SMTP, then saving the same message in the Sent folder so it shows up in the next sync
 * as outgoing and in its thread. Most IMAP servers don't save sent mail themselves; for those that do
 * (Gmail, Outlook.com, some hosted servers), the credentials say `saveSent: false` to avoid a second copy.
 */
import { createTransport } from "nodemailer";
import type { SentMessageInfo } from "nodemailer/lib/smtp-transport/index.js";
import type { ImapCredentials, OutgoingMessage, SendResult } from "@usualmail/core";
import { isLoopback, type ConnectionTimeouts, type ImapConnection } from "./connection.ts";
import { CREATE_NAMES, createFolder, discoverFolders } from "./folders.ts";
import { composeMessage } from "../message/compose.ts";
import type { Names } from "../names.ts";
import { SendUnsure } from "../web-api.ts";

export function smtpTransport(smtp: ImapCredentials["smtp"], timeouts: ConnectionTimeouts) {
  return createTransport({
    host: smtp.host,
    port: smtp.port,
    secure: smtp.secure,
    // Without implicit TLS, insist on STARTTLS except on this machine.
    requireTLS: !smtp.secure && !isLoopback(smtp.host),
    // Bridges on this machine use self-signed certificates; traffic never leaves it.
    ...(isLoopback(smtp.host) ? { tls: { rejectUnauthorized: false } } : {}),
    auth: smtp.user ? { user: smtp.user, pass: smtp.password } : undefined,
    connectionTimeout: timeouts.connectMs,
    greetingTimeout: timeouts.greetingMs,
    socketTimeout: timeouts.socketMs,
  });
}

export async function sendImap(
  connection: ImapConnection,
  smtp: ImapCredentials["smtp"],
  message: OutgoingMessage,
  names: Names,
  options: { saveSent: boolean; timeouts: ConnectionTimeouts; sentFolder?: string },
): Promise<SendResult> {
  const composed = await composeMessage(message);
  const transport = smtpTransport(smtp, options.timeouts);
  const notes: string[] = [];
  /** Whether the server had said to go on with the message itself (DATA). */
  let handedOver = false;
  transport.use("stream", (mail, next) => {
    // nodemailer lets the message flow only then; what it reads ahead of that stays in this stream.
    mail.message.processFunc((stream) => stream.once("resume", () => void (handedOver = true)));
    next();
  });
  try {
    const info = await transport.sendMail({ envelope: { from: message.from.email, to: composed.recipients }, raw: composed.raw });
    if (info.rejected.length) notes.push(`Sent, but not to ${refusedOf(info)}`);
  } catch (error) {
    // Without an answer to the message, the server may have taken it before the connection broke off.
    if (handedOver && (error as { responseCode?: number }).responseCode === undefined) {
      throw new SendUnsure(`The connection to the SMTP server at ${smtp.host} broke off while sending`);
    }
    throw new Error(`The SMTP server at ${smtp.host} didn't take the message: ${(error as Error).message}`);
  } finally {
    transport.close();
  }
  if (options.saveSent) {
    try {
      // No retry: an APPEND cut off by a dropped connection may already have landed.
      await connection.run(async (client) => {
        const map = await discoverFolders(client, names, options.sentFolder);
        // A Sent folder named by hand that isn't there yet is made under that name, so the copy lands where sync reads.
        const sent = map.byRole.sent ?? (options.sentFolder !== undefined
          ? (await client.mailboxCreate(options.sentFolder)).path
          : await createFolder(client, CREATE_NAMES.sent!));
        await client.append(sent, composed.rawWithBcc, ["\\Seen"]);
      }, false);
    } catch (error) {
      // The message went out; failing here would invite sending it twice. Say that its Sent copy is missing.
      const reason = (error as { responseText?: string; message?: string })?.responseText || (error as Error)?.message || String(error);
      notes.push(`Sent, but no copy was saved to the Sent folder: ${reason}`);
    }
  }
  return { messageId: composed.messageId, content: composed.content, ...(notes.length && { note: notes.join(" ") }) };
}

/** Whom the server refused although it took the mail for the others, each with its words. */
function refusedOf(info: SentMessageInfo): string {
  const words = new Map((info.rejectedErrors ?? []).map((error) => [(error as { recipient?: string }).recipient, error.response]));
  return info.rejected.map((address) => {
    const why = words.get(address)?.trim();
    return why ? `${address}: ${why}` : address;
  }).join("; ");
}
