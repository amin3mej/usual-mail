// Who may owe an answer to a message, by the plain rules (docs/contract-answers.md, "What owes an answer"), and whether the
// lists could hold its thread.

import { HOME_CATEGORIES, type AnswerOwedBy } from "@usualmail/core";
import { inboxes, type InboxRow, type MessageRow, type ThreadRow } from "../db/index.ts";
import { sendingOf } from "../sending/names.ts";
import { UNANSWERED } from "../sending/people.ts";
import type { Ctx } from "../service/context.ts";

/** Every address the person's inboxes write from, lower case: of all of them, and of each. */
export interface OwnAddresses {
  all: ReadonlySet<string>;
  of(inboxId: string): ReadonlySet<string>;
}

/** Read once, when first needed. */
export function ownAddresses(ctx: Ctx): () => Promise<OwnAddresses> {
  let found: Promise<OwnAddresses> | null = null;
  const read = async (): Promise<OwnAddresses> => {
    const rows: InboxRow[] = await ctx.db.select().from(inboxes);
    const each = new Map(rows.map((row) => [row.id, new Set(sendingOf(row).addresses.map((address) => address.email))]));
    return { all: new Set([...each.values()].flatMap((set) => [...set])), of: (inboxId) => each.get(inboxId) ?? new Set() };
  };
  return () => (found ??= read());
}

type Mail = Pick<MessageRow, "inboxId" | "outgoing" | "from" | "to" | "cc" | "automated" | "listId">;

/** Who would owe an answer to a thread's newest message, if it asked something; null when nobody would. */
export function whoOwes(mail: Mail, own: OwnAddresses, blocked: ReadonlySet<string>): AnswerOwedBy | null {
  // Machine-sent mail and an automatic answer wait for nobody.
  if (mail.automated) return null;
  const to = mail.to.map((address) => address.email.toLowerCase());
  if (mail.outgoing) return to.some((email) => !own.all.has(email) && !UNANSWERED.test(email) && !blocked.has(email)) ? "them" : null;
  const from = mail.from.email.toLowerCase();
  if (mail.listId || own.all.has(from) || UNANSWERED.test(from) || blocked.has(from)) return null;
  const mine = own.of(mail.inboxId);
  // Only copied in: others were asked. Named nowhere (forwarded, or in Bcc), it came to them all the same.
  if (!to.some((email) => mine.has(email)) && mail.cc.some((address) => mine.has(address.email.toLowerCase()))) return null;
  return "you";
}

/**
 * Whether the thread, where it is now, may be on the list of this side's answers: only then is it worth asking whether its
 * mail asked something. The lists leave out more, which passes by itself (a stack, a snooze: service/lists.ts).
 */
export function mayBeListed(thread: Pick<ThreadRow, "trashed" | "removed" | "screened" | "done" | "category">, owedBy: AnswerOwedBy): boolean {
  if (thread.trashed || thread.removed || thread.screened) return false;
  return owedBy === "them" || (!thread.done && (HOME_CATEGORIES as readonly string[]).includes(thread.category));
}
