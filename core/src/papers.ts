/**
 * An inbox's receipts and invoices of some time, a month (docs/contract-papers.md; the owner's order of 2026-12-23): the
 * mails that are one, what each says of the money, and the files it brought. Person only.
 */
import type { Address, AttachmentMeta, Id, IsoTime, PAYMENT_CATEGORIES, Page, PaymentDetails } from "./domain.ts";

/** One inbox's papers dated from `after` on and before `before`: a month, as the person's own days begin. */
export interface PapersQuery {
  inboxId: Id;
  after: IsoTime;
  before: IsoTime;
  cursor?: string;
  limit?: number;
}

/** One mail that is a receipt or an invoice. A thread may hold several. */
export interface Paper {
  /** The mail. */
  messageId: Id;
  threadId: Id;
  inboxId: Id;
  /** The mail's own date. */
  date: IsoTime;
  from: Address;
  subject: string;
  category: (typeof PAYMENT_CATEGORIES)[number];
  /**
   * What the server's AI read in the thread (`Thread.payment`), when this mail says the amount it read. One that doesn't,
   * beside one that does, has the `party` alone. Absent until the thread has been read.
   */
  payment?: PaymentDetails;
  /** The files it brought (`isPaperFile`). None: the mail itself is the paper. */
  files: AttachmentMeta[];
}

/** Mail of that time that may be a receipt or an invoice and isn't in the list. */
export interface PapersMissing {
  /** Threads that are one, from senders nobody has let in: they wait at Screening. */
  screened: number;
  /** Threads nobody has sorted: the AI isn't set up, hasn't come to them, or leaves them, being done before it could. */
  unsorted: number;
  /** When the oldest mail the server took from the mailbox is from; null when it took none. */
  heldSince: IsoTime | null;
}

export interface PapersPage extends Page<Paper> {
  /** On the first page. */
  missing?: PapersMissing;
}

/** What mail programs add to a mail by themselves: its signature, a calendar entry, the sender's card, a delivery report. */
const ADDED = new Set([
  "application/pkcs7-signature", "application/x-pkcs7-signature", "application/pgp-signature", "application/pgp-keys",
  "application/ics", "text/calendar", "text/vcard", "text/x-vcard", "text/directory", "message/delivery-status",
  "message/disposition-notification",
]);

/** Whether a file is kept with a receipt or an invoice: any but a picture in the mail's text and what programs add. */
export function isPaperFile(file: Pick<AttachmentMeta, "inline" | "mimeType">): boolean {
  return !file.inline && !ADDED.has(file.mimeType.toLowerCase());
}
