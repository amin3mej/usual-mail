/**
 * Sending through Gmail, and the addresses the account may send from. Gmail keeps the Sent copy itself.
 */
import type { Address, OutgoingMessage, SendResult } from "@usualmail/core";
import type { GmailClient } from "./client.ts";
import { COST } from "./limits.ts";
import { composeMessage } from "../message/compose.ts";

/** A raw message over this many bytes is uploaded rather than put in JSON, whose base64 makes it a third larger again. */
const UPLOAD_OVER_BYTES = 1024 * 1024;

/**
 * Sends through Gmail. A reply goes into its thread: Gmail wants the thread id, the References and
 * In-Reply-To headers, and a matching subject. The thread id is the reply's `threadKey`; without one, it is
 * looked up from the parent's Message-ID. Never sent twice: a try whose outcome isn't known ends in an error that says
 * so (`SendUnsure`).
 */
export async function sendGmail(client: GmailClient, message: OutgoingMessage): Promise<SendResult> {
  const composed = await composeMessage(message, { forms: "withBcc" });
  let threadId = message.threadKey;
  if (!threadId && message.inReplyTo) {
    const found = await client.request<{ messages?: { id: string; threadId: string }[] }>("GET", "/messages", {
      cost: COST.messagesList,
      query: { q: `rfc822msgid:${message.inReplyTo}`, includeSpamTrash: true, maxResults: 1 },
    });
    threadId = found.messages?.[0]?.threadId;
  }
  const metadata = threadId ? { threadId } : {};
  const large = composed.rawWithBcc.byteLength > UPLOAD_OVER_BYTES;
  const response = await client.response("POST", "/messages/send", {
    cost: COST.messagesSend,
    once: true,
    ...(large
      ? { query: { uploadType: "multipart" }, upload: multipartRelated(metadata, composed.rawWithBcc) }
      : { body: { raw: composed.rawWithBcc.toString("base64url"), ...metadata } }),
  });
  // Gmail may put its own Message-ID on the sent message; report the one it kept. Taken is taken: nothing that goes wrong
  // from here on, not even the rest of this answer, may make it look otherwise.
  try {
    const sent = (await response.json()) as { id: string };
    const meta = await client.request<{ payload?: { headers?: { name: string; value: string }[] } }>("GET", `/messages/${encodeURIComponent(sent.id)}`, {
      cost: COST.messagesGet,
      query: { format: "metadata", metadataHeaders: ["Message-ID"] },
    });
    const header = meta.payload?.headers?.find((h) => h.name.toLowerCase() === "message-id")?.value;
    const kept = header?.trim().replace(/^<|>$/g, "");
    if (kept) return { messageId: kept, content: composed.content };
  } catch {
    // Fall back to the id it was sent with.
  }
  return { messageId: composed.messageId, content: composed.content };
}

/** Google's multipart upload: the message's metadata as JSON, then the message itself, in one multipart/related body. */
function multipartRelated(metadata: { threadId?: string }, raw: Uint8Array): { type: string; bytes: Uint8Array } {
  const boundary = `usual-mail-${crypto.randomUUID()}`;
  const head = Buffer.from(
    `--${boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n${JSON.stringify(metadata)}\r\n--${boundary}\r\nContent-Type: message/rfc822\r\n\r\n`,
  );
  const tail = Buffer.from(`\r\n--${boundary}--\r\n`);
  return { type: `multipart/related; boundary=${boundary}`, bytes: Buffer.concat([head, raw, tail]) };
}

/**
 * The account's "Send mail as" addresses (`users.settings.sendAs.list`, which the app's scope covers): its own first, then
 * the others Gmail has confirmed. One still to be confirmed there is left out: Gmail would send from the account's own.
 */
export async function gmailSendAddresses(client: GmailClient): Promise<Address[]> {
  const answer = await client.request<{ sendAs?: SendAs[] }>("GET", "/settings/sendAs", { cost: COST.sendAsList });
  const list = (answer.sendAs ?? []).filter((entry) => entry.sendAsEmail && (entry.isPrimary || entry.verificationStatus === "accepted"));
  list.sort((a, b) => Number(b.isPrimary ?? false) - Number(a.isPrimary ?? false));
  return list.map((entry) => ({ email: entry.sendAsEmail!.toLowerCase(), ...(entry.displayName?.trim() && { name: entry.displayName.trim() }) }));
}

/** What this reads of Google's SendAs resource. */
interface SendAs {
  sendAsEmail?: string;
  displayName?: string;
  isPrimary?: boolean;
  /** `accepted` or `pending`; absent on the account's own address. */
  verificationStatus?: string;
}
