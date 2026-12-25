/**
 * Writing and sending mail (docs/contract-sending.md): drafts, the address a mail goes out from, a send held so it can
 * be taken back or sent later, attached files, forwarding, and who a mail may be written to.
 */
import type { Actor, Address, Id, IsoTime } from "./domain.ts";

/** How long an app holds a send, in seconds, so the person can take it back (`SendInput.undoSeconds`). */
export const UNDO_SEND_SECONDS = 10;
/** The longest a send may be held for taking back, in seconds. */
export const UNDO_SEND_MAX_SECONDS = 120;
/** How far ahead a send may be planned, in days. */
export const SEND_LATER_MAX_DAYS = 366;
/**
 * A planned send this late (the server was off, or its inbox couldn't be reached to start it) isn't sent any more: the
 * draft is `failed` and says so, since a mail meant for yesterday morning may no longer be right.
 */
export const SEND_LATE_MS = 24 * 60 * 60_000;
/** The longest signature, in characters. */
export const SIGNATURE_MAX_LENGTH = 2_000;
/** The most addresses a person may add to an inbox to send from. */
export const SEND_ALIASES_MAX = 20;
/** The most files a draft may carry, the forwarded mail's own included. */
export const DRAFT_FILES_MAX = 50;

/**
 * `queued`: the person sent it and the server holds it until `sendAt`, for the seconds it can be taken back or for a
 * time they chose. `unsendDraft` makes it a `draft` again.
 */
export type DraftState = "draft" | "queued" | "sending" | "sent" | "failed";

/** A file on a draft. */
export interface DraftFile {
  id: Id;
  filename: string;
  mimeType: string;
  /** Bytes. */
  size: number;
  /**
   * True for a file of the mail being forwarded: it stays in the mailbox and is taken from there when the draft is
   * sent. Absent for a file the person added.
   */
  forwarded?: true;
}

/**
 * `draft`, `queued` and `failed` drafts are listed. A sent draft that carries a `note` is kept for a day from its
 * `updatedAt` (when it was sent), in its thread's `drafts`, so the note can be shown; a sent draft without one is
 * removed once sent. A draft left `sending` by a stop is `failed` after the next start, saying it may have gone out.
 */
export interface Draft {
  id: Id;
  inboxId: Id;
  /** Set for a reply. */
  threadId?: Id;
  inReplyToMessageId?: Id;
  /**
   * The address it goes out from: one of its inbox's `sending.addresses`. For a reply the address the answered mail came
   * to. Absent from a server before 0.4.0, which sends from the inbox's own.
   */
  from?: string;
  to: Address[];
  cc: Address[];
  bcc: Address[];
  subject: string;
  /** Plain text: the person's own words. The server adds the signature, and the quoted or forwarded mail, as it sends. */
  body: string;
  /** For a reply: the answered mail is quoted under it. */
  quote?: boolean;
  /** Set for a forward: the message it passes on. The server adds that mail under the person's words as it sends. */
  forwardOf?: Id;
  /** The files it carries, in order. Absent from a server before 0.4.0. */
  files?: DraftFile[];
  /**
   * Whose words it holds: whoever changed it last. An agent may change or delete only a draft an agent wrote and no
   * person changed since. A person may change or delete any.
   */
  createdBy: Actor;
  state: DraftState;
  /** When a `queued` draft goes out. Only with that state. */
  sendAt?: IsoTime;
  updatedAt: IsoTime;
  /** Why sending failed. */
  error?: string;
  /** Something a person should know about a send that worked, for example that no copy was saved to Sent. */
  note?: string;
  /** Rises with every change to the draft and may rise by more than one. Of two copies, keep the higher. */
  version: number;
}

/**
 * A draft as written. Changing one (`id`) replaces `to`, `cc`, `bcc`, `subject` and `body`; `from`, `quote` and
 * `forwardOf` left out stay as they are, and its files stay whatever is sent. A `queued` draft is taken back first
 * (`unsendDraft`): changing one is `conflict`.
 */
export interface DraftInput {
  /** Set to change an existing draft. */
  id?: Id;
  /** A new mail's draft may move to another inbox (its files too); a reply's or a forward's can't. */
  inboxId: Id;
  threadId?: Id;
  inReplyToMessageId?: Id;
  /** One of the inbox's `sending.addresses`. Left out of a new draft: the address the answered mail came to, else the inbox's own. */
  from?: string;
  to: Address[];
  cc?: Address[];
  bcc?: Address[];
  subject: string;
  body: string;
  /** Quote the answered mail under the reply. Default false. */
  quote?: boolean;
  /** A message of this inbox to pass on. Not with `threadId`: a forward starts its own conversation. */
  forwardOf?: Id;
  /**
   * With `id`: the draft's `version` these words were written over. One changed since isn't written over (`conflict`),
   * so an older copy, open on another device, never takes the place of newer words. Without it they go over what is
   * there.
   */
  version?: number;
}

/** How to send a draft. Neither time: now. */
export interface SendInput {
  /** At this time, from now to `SEND_LATER_MAX_DAYS` ahead. */
  at?: IsoTime;
  /** After this many seconds, up to `UNDO_SEND_MAX_SECONDS`, so it can be taken back. Not with `at`. */
  undoSeconds?: number;
  /** The person's time zone (IANA), for the date in the line over a quoted mail. Default: the server's. */
  tz?: string;
  /**
   * The draft's `version` as the person saw it. One changed since isn't sent (`conflict`), so only what they read goes
   * out. Without it the draft goes out as the server has it.
   */
  version?: number;
}

/** A file to add to a draft. */
export interface DraftFileInput {
  filename: string;
  mimeType: string;
  content: Uint8Array;
}

/** An address an inbox may send from. */
export interface SendAddress {
  /** Lower case. */
  email: string;
  /** The name people see beside it. */
  name: string;
  /**
   * `inbox`: the mailbox's own address. `mailbox`: one the mailbox itself knows (Gmail's "Send mail as", confirmed
   * there). `person`: one the person added here (IMAP).
   */
  source: "inbox" | "mailbox" | "person";
}

/** How an inbox sends (docs/contract-sending.md, "Who a mail is from"). */
export interface InboxSending {
  /** Where it may send from, its own address first. Never empty. */
  addresses: SendAddress[];
  /**
   * The name the person chose for this inbox's own address, or null: then it is the one the mailbox has for it, else the
   * one on the newest mail sent from it, else the inbox's name in Usual Mail. An address without a name of its own
   * carries the same.
   */
  name: string | null;
  /** Added under every mail sent from this inbox. Plain text; empty for none. */
  signature: string;
}

/** What a person may change of how an inbox sends. */
export interface InboxSendingPatch {
  /** The name people see. Null goes back to the mailbox's own. */
  name?: string | null;
  signature?: string;
  /**
   * IMAP only: the other addresses this mailbox may send from, replacing those added before. A Gmail inbox takes its
   * from Gmail's own "Send mail as", and an Outlook inbox sends from its own address alone (`invalid` for both), since
   * those services put the account's address on mail from any other.
   */
  aliases?: Address[];
}

/** What this server's sending can do (`ServerInfo.sending`). Absent from a server before 0.4.0: an app then offers no writing. */
export interface SendingInfo {
  /** The most the files of one mail may weigh together, in bytes, the forwarded mail's included. */
  maxFilesBytes: number;
}

/** Someone a mail may be written to, for suggestions as a person types. */
export interface Person {
  email: string;
  name?: string;
  /** Their newest mail with these inboxes, either way. */
  lastAt: IsoTime;
}

export interface PeopleQuery {
  /** What was typed: the start of a word of their name, or of their address. Empty: the people written to last. */
  q?: string;
  /** The inbox the mail goes out from: its people come first, then the other inboxes'; nobody it has blocked. */
  inboxId?: Id;
  /** Default 8, at most 50. */
  limit?: number;
}
