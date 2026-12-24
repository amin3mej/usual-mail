// Keeping the provider in step: what each incoming message should look like there, given its thread, and
// recording what the provider did. Only the differences are sent. Runs under `ctx.lock`.

import { FILED_CATEGORIES, type Category, type FiledCategory, type ProviderKind, type ProviderOp, type ProviderOpResult, type ProviderPlacement, type Stack, type Task } from "@usualmail/core";
import { and, asc, eq, isNotNull, sql } from "drizzle-orm";
import { serverTimeZone, zonedDate } from "../ai/payment-dates.ts";
import { inboxes, messages, threads, type MessageRow } from "../db/index.ts";
import { inList } from "../db/params.ts";
import type { Ctx } from "../service/context.ts";
import { inInboxCategory, waiting, type Asked } from "../service/state.ts";
import { runBatch } from "../service/store.ts";
import { inboxMail, movedHere, movesAlone } from "./folders.ts";

export interface PlannedOp {
  op: ProviderOp;
  messageId: string;
  threadId: string;
}

/**
 * Trashing and untrashing go first, in their own round, since they can rename a message. Then seen flags,
 * then placement, so a move that renames a message comes after the flag change on its old name.
 */
export type Phase = "trash" | "place";

/** Which threads to compare: some, or every thread of an inbox (the repair after a start or a reconnect). */
export type Scope = { threadIds: string[] } | { inboxId: string };

export interface Belongs {
  inInbox: boolean;
  category: FiledCategory | null;
  screened: boolean;
  stack?: Stack;
  /** With the Snoozed label: Gmail's and Outlook's, while the thread waits to come back. Never for IMAP. */
  snoozed?: true;
  /** With the Tasks label: Gmail's and Outlook's, while the thread has an open task (`labelledTask`). Never for IMAP. */
  task?: true;
}

/**
 * Whether a thread carries Gmail's Tasks label (the owner's decision of 2026-12-05): it has a task served, isn't done,
 * isn't screened unless the task is a person's own (the review of 1972de6: their label stays, shown once the sender is
 * let in), and isn't an appointment whose day has passed where the server runs (its time zone, `timeZone`): the apps
 * leave those out of Tasks by the person's own date, so the label goes too (`labelledPastAppointments`).
 */
export function labelledTask(thread: { task?: Task | null; done: boolean; screened: boolean }, now: number, timeZone: string): boolean {
  const task = thread.task;
  // On a screened thread only a person's own label stays (they put it there in Gmail); the AI's task never shows there.
  if (!task || thread.done || (thread.screened && task.source === "ai")) return false;
  return !(task.kind === "appointment" && task.due !== null && task.due.date < zonedDate(now, timeZone));
}

/**
 * Whether the provider keeps labels beside its inbox, so the server's own sorting only labels there and never moves
 * mail (Gmail; the owner's decision of 2026-12-01; Outlook with its categories), or keeps one folder per message and
 * nothing beside it (IMAP), where sorting moves it.
 */
export function labelsOnly(provider: ProviderKind): boolean {
  return provider !== "imap";
}

/**
 * Where a thread's messages belong at the provider (docs/contract-sync.md, "Providers"). In Gmail and Outlook, in the
 * inbox unless done or kept out of it (`keptOut`), under its filed category's label, the Screening label while
 * screened, its stack's label and the Snoozed label while it waits to come back: the server's own sorting only labels.
 * In IMAP, a conversation or undecided thread in the inbox exactly when it shows in Home (not screened, not done, on no
 * stack, not waiting), a filed category's thread in its folder (a notification too, though Home shows it), in Screening
 * while screened, and with its stack's keyword.
 */
export function belongsAt(
  thread: { category: Category; screened: boolean; done: boolean; stack: Stack | null; comeBackAt: number | null; keptOut?: boolean; task?: Task | null },
  now: number,
  provider: ProviderKind,
  timeZone = "UTC",
): Belongs {
  const filed = (FILED_CATEGORIES as readonly string[]).includes(thread.category) ? thread.category as FiledCategory : null;
  if (labelsOnly(provider)) {
    const place: Belongs = { inInbox: !thread.done && !thread.keptOut, category: filed, screened: thread.screened };
    if (thread.stack) place.stack = thread.stack;
    if (!thread.done && waiting(thread, now)) place.snoozed = true;
    if (labelledTask(thread, now, timeZone)) place.task = true;
    return place;
  }
  const inInbox = inInboxCategory(thread.category) && !thread.screened && !thread.done && !thread.stack && !waiting(thread, now);
  const place: Belongs = { inInbox, category: filed, screened: thread.screened };
  return thread.stack ? { ...place, stack: thread.stack } : place;
}

/**
 * Whether the provider has a message where it belongs. A category is compared only where the provider reports one:
 * IMAP's Screening folder keeps none, and the server keeps it then. A mailbox that can't keep stacks reports none; a
 * stack alone is then no reason to write. A snooze is compared where the mailbox keeps one (Gmail), which reports the
 * Snoozed label only while it is there. So is the Tasks label; a placement an older version stored doesn't say
 * (no `task`: `withTaskKnown`), so on a thread that has or had a task here (`taskTouched`) it may be wrong either way
 * and is written (the review of 24be613: 0.2.0 archived such threads and left the label on).
 */
function placedRight(current: ProviderPlacement, want: Belongs, provider: ProviderKind, taskTouched: boolean): boolean {
  if (current.inInbox !== want.inInbox || Boolean(current.screened) !== want.screened) return false;
  if (current.category !== undefined && (current.category ?? null) !== want.category) return false;
  if (labelsOnly(provider) && Boolean(current.snoozed) !== Boolean(want.snoozed)) return false;
  if (labelsOnly(provider) && (current.task === undefined ? taskTouched : Boolean(current.task) !== Boolean(want.task))) return false;
  return current.stack === undefined || (current.stack ?? null) === (want.stack ?? null);
}

/** What planning reads: never a message's text or HTML, since a whole inbox is compared at once. */
const OF_THREAD = {
  id: threads.id,
  removed: threads.removed,
  gatePending: threads.gatePending,
  trashed: threads.trashed,
  category: threads.category,
  screened: threads.screened,
  done: threads.done,
  stack: threads.stack,
  comeBackAt: threads.comeBackAt,
  keptOut: threads.keptOut,
  task: threads.task,
  taskAi: threads.taskAi,
  taskChoice: threads.taskChoice,
};
const OF_MESSAGE = {
  id: messages.id,
  ref: messages.ref,
  placement: messages.placement,
  folder: messages.folder,
  leftInTrash: messages.leftInTrash,
  returns: messages.returns,
  seen: messages.seen,
  unread: messages.unread,
};

export async function planOps(ctx: Ctx, scope: Scope, phase: Phase): Promise<PlannedOp[]> {
  const now = ctx.now();
  const timeZone = serverTimeZone(ctx.host.timeZone);
  if ("threadIds" in scope && scope.threadIds.length === 0) return [];
  const rows = await ctx.db.select({ thread: OF_THREAD, message: OF_MESSAGE, provider: inboxes.provider }).from(messages)
    .innerJoin(threads, eq(threads.id, messages.threadId))
    .innerJoin(inboxes, eq(inboxes.id, messages.inboxId))
    .where(and(
      "threadIds" in scope ? inList(messages.threadId, scope.threadIds) : eq(messages.inboxId, scope.inboxId),
      // The server never places or flags outgoing mail, so Sent stays as the provider keeps it.
      eq(messages.outgoing, false),
    ))
    .orderBy(asc(messages.date), asc(messages.id));
  const seenOps: PlannedOp[] = [];
  const otherOps: PlannedOp[] = [];
  // Where messages move one by one (Outlook), only some of a thread's mail goes into the inbox with it.
  const byThread = new Map<string, Array<(typeof rows)[number]["message"]>>();
  for (const { thread, message, provider } of rows) {
    if (movesAlone(provider)) byThread.set(thread.id, [...byThread.get(thread.id) ?? [], message]);
  }
  const goesIn = new Map([...byThread].map(([id, list]) => [id, inboxMail(list)]));
  for (const { thread, message, provider } of rows) {
    // A stranger's thread waiting for the AI's first answer isn't written back yet (docs/contract.md, "Rules and
    // learning"); it is once the answer is in or the AI can't give one.
    if (thread.removed || message.placement.spam || thread.gatePending) continue;
    const ref = message.ref;
    const current = message.placement;
    const ids = { messageId: message.id, threadId: thread.id };
    const belongs = belongsAt(thread, now, provider, timeZone);
    const want = goesIn.get(thread.id)?.has(message.id) === false ? { ...belongs, inInbox: false } : belongs;
    const folder = !want.inInbox && message.folder !== null && { folder: message.folder };
    if (phase === "trash") {
      // A message left in the trash that isn't there yet (a trash held while the inbox was paused) goes there too.
      if ((thread.trashed || message.leftInTrash) && !current.trashed) otherOps.push({ op: { op: "trash", ref }, ...ids });
      // A message new mail left in the trash when it brought its thread back stays there (`leftInTrash`).
      if (!thread.trashed && current.trashed && !message.leftInTrash) otherOps.push({ op: { op: "untrash", ref, ...want, ...folder }, ...ids });
      continue;
    }
    if (thread.trashed || current.trashed) continue;
    if (message.seen === message.unread) seenOps.push({ op: { op: "seen", ref, seen: !message.unread }, ...ids });
    const taskTouched = thread.task !== null || thread.taskAi !== null || thread.taskChoice !== null;
    if (placedRight(current, want, provider, taskTouched)) continue;
    // In Gmail a write that doesn't move the message leaves its inbox alone: the person may have moved it since the
    // last sync, and the next sync reads that (the review of 63d93b7).
    const keepInbox = labelsOnly(provider) && current.inInbox === want.inInbox;
    otherOps.push({ op: { op: "place", ref, ...want, ...(keepInbox ? { keepInbox: true as const } : folder) }, ...ids });
  }
  return [...seenOps, ...otherOps];
}

/** What the provider refused to change of a thread, each with its first refusal's words. */
export type Refused = Partial<Record<Asked, string>>;

export interface Recorded {
  /** The threads the provider refused a change to. */
  refused: Map<string, Refused>;
  /** Notes the provider gave on changes that worked, with the thread each concerns. */
  notes: Array<{ threadId: string; note: string }>;
}

/** Stores what went through, including new refs, all together. */
export async function recordResults(ctx: Ctx, planned: readonly PlannedOp[], results: readonly ProviderOpResult[]): Promise<Recorded> {
  const refused = new Map<string, Refused>();
  const notes = new Map<string, { threadId: string; note: string }>();
  const patches = new Map<string, Partial<MessageRow>>();
  const rows = new Map((await ctx.db.select({ id: messages.id, placement: messages.placement, returns: messages.returns, provider: inboxes.provider })
    .from(messages).innerJoin(inboxes, eq(inboxes.id, messages.inboxId))
    .where(inList(messages.id, planned.map(({ messageId }) => messageId)))).map((row) => [row.id, row]));
  for (const [index, { op, messageId, threadId }] of planned.entries()) {
    const result = results[index] ?? { ok: false, error: "The provider gave no answer for this change" };
    if (!result.ok) {
      const asked = op.op === "seen" ? "seen" : "place";
      refused.set(threadId, { [asked]: result.error || "The provider refused the change", ...refused.get(threadId) });
      continue;
    }
    if (result.note) notes.set(`${threadId} ${result.note}`, { threadId, note: result.note });
    const row = rows.get(messageId);
    if (row) patches.set(messageId, { ...patches.get(messageId), ...wentThrough(row, op, result) });
  }
  await runBatch(ctx, [...patches].map(([id, patch]) => ctx.db.update(messages).set(patch).where(eq(messages.id, id))));
  return { refused, notes: [...notes.values()] };
}

/** What a change that went through leaves on its message. */
function wentThrough(row: Pick<MessageRow, "placement" | "returns"> & { provider: ProviderKind }, op: ProviderOp, result: ProviderOpResult): Partial<MessageRow> {
  const patch: Partial<MessageRow> = movesAlone(row.provider) ? movedHere(row, op, result.from) : {};
  switch (op.op) {
    case "seen":
      patch.seen = op.seen;
      break;
    case "place":
    case "untrash": {
      const placement: ProviderPlacement = {
        inInbox: op.inInbox,
        category: op.category,
        screened: op.screened,
        trashed: op.op === "place" ? row.placement.trashed : false,
        spam: row.placement.spam,
      };
      // Stored as the provider will report it: a mailbox that reported no stack keeps reporting none. A provider
      // that keeps no category while screened (IMAP) reports none then; comparing skips it. The Snoozed label only
      // while it is there.
      if (row.placement.stack !== undefined) placement.stack = op.stack ?? null;
      // A Snoozed label the mailbox couldn't keep isn't there: its absence is no change.
      if (op.snoozed && !result.withoutSnoozed) placement.snoozed = true;
      // The Tasks label likewise: one the mailbox couldn't keep isn't there. Gmail's always says (`withTaskKnown`).
      if (labelsOnly(row.provider)) placement.task = Boolean(op.task && !result.withoutTask);
      patch.placement = placement;
      break;
    }
    case "trash":
      patch.placement = { ...row.placement, trashed: true };
      break;
  }
  if (result.ref && result.ref !== op.ref) patch.ref = result.ref;
  return patch;
}

/**
 * The threads of an inbox whose messages carry the Tasks label though their appointment's day has passed where the
 * server runs: written back after each sync, so the label goes (`labelledTask`). Read through the Tasks list's partial
 * index; a handful at most.
 */
export async function labelledPastAppointments(ctx: Ctx, inboxId: string): Promise<string[]> {
  const today = zonedDate(ctx.now(), serverTimeZone(ctx.host.timeZone));
  const rows = await ctx.db.select({ id: threads.id }).from(threads).where(and(
    eq(threads.inboxId, inboxId),
    isNotNull(threads.task),
    sql`json_extract(${threads.task}, '$.kind') = 'appointment'`,
    sql`json_extract(${threads.task}, '$.due.date') < ${today}`,
    sql`EXISTS (SELECT 1 FROM ${messages} WHERE ${messages.threadId} = ${threads.id} AND json_extract(${messages.placement}, '$.task') = 1)`,
  ));
  return rows.map((row) => row.id);
}
