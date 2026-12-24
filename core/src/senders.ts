/**
 * One sender's mail as a whole (docs/contract-senders.md; the owner's order of 2026-12-23): how much somebody has sent an
 * inbox, that mail listed, and one action for all of it. Person only.
 */
import type { Avatar } from "./avatars.ts";
import type { ActionInput, Id, IsoTime } from "./domain.ts";
import type { ListQuery } from "./service.ts";
import type { Unsubscribe } from "./unsubscribe.ts";

/** One sender of one inbox. The address is compared without case. */
export interface SenderRef {
  inboxId: Id;
  address: string;
}

/** `let_in`: their mail isn't screened. `blocked`: it arrives done. `new`: nobody decided yet, so it is screened. */
export type SenderStanding = "let_in" | "blocked" | "new";
export const SENDER_STANDINGS = ["let_in", "blocked", "new"] as const satisfies readonly SenderStanding[];

/**
 * A sender and the threads they began in one inbox (`Thread.sender`), trashed ones left out: what the page about them
 * shows, and what an action for all of their mail reaches. Counted from what the server holds, so mail older than the
 * inbox's first sync isn't in it.
 */
export interface SenderMail {
  inboxId: Id;
  /** Lower case. */
  address: string;
  /** The name their newest mail gives; absent when none does. */
  name?: string;
  /** Their picture, by the same rules as on their threads. */
  avatar?: Avatar;
  standing: SenderStanding;
  /** The threads they began. */
  threads: number;
  /** Of those, how many aren't done. */
  open: number;
  /** Of those, how many are unread. */
  unread: number;
  /** How many messages they wrote in them. */
  messages: number;
  /** Their first and their newest message in them; null when none is held. */
  firstAt: IsoTime | null;
  lastAt: IsoTime | null;
  /** How asking them to stop stands, once a person asked (docs/contract.md, "Unsubscribing"). */
  unsubscribe?: Unsubscribe;
}

/** `senderThreads`: a page of one sender's threads. */
export type SenderThreadsQuery = SenderRef & Omit<ListQuery, "inboxId">;

/** What can be done to all of a sender's mail at once. */
export const SENDER_ACTIONS = ["done", "read", "trash"] as const satisfies ReadonlyArray<ActionInput["kind"]>;
export type SenderActionKind = (typeof SENDER_ACTIONS)[number];

export interface SenderActInput extends SenderRef {
  action: Extract<ActionInput, { kind: SenderActionKind }>;
}

/** What `actOnSender` did. The threads and their records come as events, not here: there may be thousands. */
export interface SenderActResult {
  /** The records' `batch`, for undoing them together. Absent when nothing changed. */
  batch?: Id;
  /** How many threads changed. */
  changed: number;
  /** The sender as they are now. */
  sender: SenderMail;
}

/** What `undoBatch` did. The threads and their records come as events. */
export interface UndoBatchResult {
  /** How many of the batch's actions were taken back. */
  undone: number;
  /**
   * The threads left as they are: something later changed the same part of them, or they are no longer in the mailbox.
   * A thread whose action the mailbox had refused isn't here, since that was put back already.
   */
  left: Id[];
}
