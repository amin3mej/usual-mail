/**
 * Builds the raw RFC 5322 form of an outgoing message with Nodemailer's MailComposer, so SMTP, the IMAP
 * Sent folder and Gmail all get the same bytes and the same Message-ID: the text and the same in HTML side by side, the
 * pictures that HTML shows beside it, and the files as real attachments.
 */
import { randomUUID } from "node:crypto";
import MailComposer from "nodemailer/lib/mail-composer";
import type { Address, OutgoingFile, OutgoingMessage, SendResult } from "@usualmail/core";
import { cleanFilename, parseMessage } from "./parse.ts";

export interface ComposedMessage {
  /** Without Bcc: what recipients get over SMTP. */
  raw: Buffer;
  /** With Bcc: for the sender's own Sent copy, and for Gmail, which removes Bcc before delivery. */
  rawWithBcc: Buffer;
  /** Without angle brackets. */
  messageId: string;
  /** Every recipient, for the SMTP envelope. */
  recipients: string[];
  /** What it says, as a sync would read it back (`SendResult.content`). */
  content: NonNullable<SendResult["content"]>;
}

/** The forms a provider needs: Gmail only the one with Bcc. Each holds the whole message, so none is built for nothing. */
export type Forms = "both" | "withBcc";

export async function composeMessage(message: OutgoingMessage, options: { date?: Date; forms?: Forms } = {}): Promise<ComposedMessage> {
  const date = options.date ?? new Date();
  const domain = message.from.email.split("@")[1]?.trim() || "usual-mail.invalid";
  const messageId = `${randomUUID()}@${domain}`;
  const references = [...(message.references ?? [])];
  if (message.inReplyTo && !references.includes(message.inReplyTo)) references.push(message.inReplyTo);
  const files = message.files ?? [];
  const build = async (keepBcc: boolean, withFiles = true) => {
    const node = new MailComposer({
      from: toNodemailer(message.from),
      to: message.to.map(toNodemailer),
      cc: message.cc.map(toNodemailer),
      bcc: message.bcc.map(toNodemailer),
      subject: message.subject,
      text: message.text,
      ...(message.html !== undefined && { html: message.html }),
      ...(withFiles && files.length > 0 && {
        attachments: files.map((file) => ({
          filename: file.filename,
          contentType: file.mimeType,
          content: Buffer.from(file.content.buffer, file.content.byteOffset, file.content.byteLength),
          // A file is always a real attachment; only a picture the HTML shows by its Content-ID goes beside the HTML.
          ...(file.contentId === undefined ? { contentDisposition: "attachment" as const } : { contentDisposition: "inline" as const, cid: file.contentId }),
        })),
      }),
      messageId: `<${messageId}>`,
      date,
      inReplyTo: message.inReplyTo ? `<${message.inReplyTo}>` : undefined,
      references: references.length ? references.map((id) => `<${id}>`) : undefined,
      disableFileAccess: true,
      disableUrlAccess: true,
      newline: "\r\n",
    }).compile();
    node.keepBcc = keepBcc;
    return node.build();
  };
  const recipients = [...message.to, ...message.cc, ...message.bcc].map((address) => address.email);
  if (!recipients.length) throw new Error("The message has no recipients.");
  // Read back without its files, whose bytes say nothing here: their names, types and sizes are known.
  const read = await parseMessage(await build(true, false), { ownAddresses: [] });
  const rawWithBcc = await build(true);
  return {
    raw: options.forms === "withBcc" || message.bcc.length === 0 ? rawWithBcc : await build(false),
    rawWithBcc,
    messageId,
    recipients,
    content: {
      ...(read.text !== undefined && { text: read.text }),
      ...(read.html !== undefined && { html: read.html }),
      attachments: files.map(describeFile),
    },
  };
}

/** A file as a sync names it once the mail comes back. */
export function describeFile(file: OutgoingFile): { filename: string; mimeType: string; size: number } {
  return {
    filename: cleanFilename(file.filename) ?? file.filename,
    mimeType: file.mimeType.split(";")[0]!.trim().toLowerCase(),
    size: file.content.byteLength,
  };
}

function toNodemailer(address: Address): { name: string; address: string } {
  return { name: address.name ?? "", address: address.email };
}
