// Store helpers shared by the service and the sync engine. Callers hold `ctx.lock` when they write.

import { and, asc, eq, gt, sql } from "drizzle-orm";
import type { BatchItem } from "drizzle-orm/batch";
import { PAYMENT_CATEGORIES, type Address, type Category } from "@usualmail/core";
import type { SenderStatus } from "../db/index.ts";
import { actions, inboxes, messages, senders, threads, type ActionRow, type InboxRow, type MessageRow, type ThreadRow } from "../db/index.ts";
import { inList, insertChunks } from "../db/params.ts";
import type { Ctx } from "./context.ts";
import { answersSince } from "../answers/due.ts";
import { settleSenders, settleThreadAvatars } from "../avatars/settle.ts";
import { retireUndo } from "./records.ts";
import { toThread } from "./rows.ts";
import { stateColumns, stateOf, type ThreadState } from "./state.ts";

/** Runs statements together, all or nothing. */
export async function runBatch(ctx: Ctx, statements: BatchItem<"sqlite">[]): Promise<void> {
  if (statements.length === 0) return;
  await ctx.db.batch(statements as [BatchItem<"sqlite">, ...BatchItem<"sqlite">[]]);
}

export async function getInbox(ctx: Ctx, id: string): Promise<InboxRow | undefined> {
  return ctx.db.select().from(inboxes).where(eq(inboxes.id, id)).get();
}

export async function getThread(ctx: Ctx, id: string): Promise<ThreadRow | undefined> {
  return ctx.db.select().from(threads).where(eq(threads.id, id)).get();
}

/** These threads as they are now, by id; one that isn't there is left out. */
export async function getThreads(ctx: Ctx, ids: readonly string[]): Promise<Map<string, ThreadRow>> {
  if (ids.length === 0) return new Map();
  const rows = await ctx.db.select().from(threads).where(inList(threads.id, ids));
  return new Map(rows.map((row) => [row.id, row]));
}

export async function requireThreadRow(ctx: Ctx, id: string): Promise<ThreadRow> {
  const row = await getThread(ctx, id);
  if (!row) throw new Error(`Thread ${id} vanished while it was being changed`);
  return row;
}

export async function getRecord(ctx: Ctx, id: string): Promise<ActionRow | undefined> {
  return ctx.db.select().from(actions).where(eq(actions.id, id)).get();
}

/** These records as they are now, in the order named; one that isn't there is left out. */
export async function getRecords(ctx: Ctx, ids: readonly string[]): Promise<ActionRow[]> {
  if (ids.length === 0) return [];
  const rows = new Map((await ctx.db.select().from(actions).where(inList(actions.id, ids))).map((row) => [row.id, row]));
  return ids.flatMap((id) => rows.get(id) ?? []);
}

/**
 * Whether a person sees a message of a thread whose sender is `sender`: every message but what a blocked sender wrote
 * into someone else's thread, which changes nothing a person sees (docs/contract-sync.md, "Sync"). A thread a blocked
 * sender started still shows their messages; it is done, in no list but search.
 */
export function shownIn(sender: string | null, blocked: Set<string>): (message: { outgoing: boolean; from: Address }) => boolean {
  return (message) => {
    if (message.outgoing) return true;
    const from = message.from.email.toLowerCase();
    return from === sender || !blocked.has(from);
  };
}

/** What state needs of a message a person sees. */
export type MessageFlag = Pick<MessageRow, "id" | "unread" | "outgoing" | "from">;
type FlagsOf = Pick<ThreadRow, "id" | "inboxId" | "sender">;

/** Each thread's messages a person sees, oldest first, with what state needs. */
export async function messageFlags(ctx: Ctx, rows: readonly FlagsOf[]): Promise<Map<string, MessageFlag[]>> {
  const flags = new Map<string, MessageFlag[]>(rows.map((row) => [row.id, []]));
  if (rows.length === 0) return flags;
  const shown = new Map<string, (message: MessageFlag) => boolean>();
  const blocked = new Map<string, Set<string>>();
  for (const row of rows) {
    if (!blocked.has(row.inboxId)) blocked.set(row.inboxId, await blockedSenders(ctx, row.inboxId));
    shown.set(row.id, shownIn(row.sender, blocked.get(row.inboxId)!));
  }
  const list = await ctx.db.select({ id: messages.id, threadId: messages.threadId, unread: messages.unread, outgoing: messages.outgoing, from: messages.from })
    .from(messages).where(inList(messages.threadId, [...flags.keys()])).orderBy(asc(messages.date), asc(messages.id));
  for (const { threadId, ...flag } of list) if (shown.get(threadId)!(flag)) flags.get(threadId)!.push(flag);
  return flags;
}

/** The newest incoming message a person sees, or the newest at all: what `unread` marks. */
export function newestOf(flags: readonly MessageFlag[]): string | null {
  return (flags.findLast((m) => !m.outgoing) ?? flags.at(-1))?.id ?? null;
}

export async function threadState(ctx: Ctx, row: ThreadRow): Promise<ThreadState> {
  return (await threadStates(ctx, [row])).get(row.id)!;
}

export async function threadStates(ctx: Ctx, rows: readonly ThreadRow[]): Promise<Map<string, ThreadState>> {
  const flags = await messageFlags(ctx, rows);
  return new Map(rows.map((row) => [row.id, stateOf(row, flags.get(row.id)!)]));
}

/** `saveThreadStates` for one thread. Returns the thread as it is now; the caller sends the event. */
export async function saveThreadState(ctx: Ctx, threadId: string, state: ThreadState): Promise<ThreadRow> {
  return (await saveThreadStates(ctx, [{ threadId, state }])).rows.get(threadId)!;
}

export interface SavedStates {
  /** Every thread named, as it is now. */
  rows: Map<string, ThreadRow>;
  /** Those whose version rose. */
  changed: Set<string>;
}

/**
 * Writes states to threads and their messages' unread flags, all or nothing, each thread named once. A thread anything
 * changes on goes up one version; its revision goes up only when where it is changes: its category, screened, done, stack,
 * come-back time or trash. A thread put back in the category the AI read it in gets back what it read (`details`). A one-time code needs no summary, and a thread no longer screened no longer waits at the gate.
 * The caller sends the events.
 */
export async function saveThreadStates(ctx: Ctx, changes: ReadonlyArray<{ threadId: string; state: ThreadState }>): Promise<SavedStates> {
  const ids = changes.map(({ threadId }) => threadId);
  const rows = await getThreads(ctx, ids);
  const unreadNow = new Set((await ctx.db.select({ id: messages.id }).from(messages)
    .where(and(inList(messages.threadId, ids), eq(messages.unread, true)))).map((m) => m.id));
  const statements: BatchItem<"sqlite">[] = [];
  const toUnread: string[] = [];
  const toRead: string[] = [];
  const changed = new Set<string>();
  const retasked = new Map<string, string[]>();
  let answersAgain = false;
  let work = false;
  for (const { threadId, state } of changes) {
    const row = rows.get(threadId);
    if (!row) throw new Error(`Thread ${threadId} vanished while it was being changed`);
    const columns = stateColumns(state);
    const nowUnread = state.unreadMessageIds.filter((id) => !unreadNow.has(id));
    const nowRead = state.readMessageIds.filter((id) => unreadNow.has(id));
    const columnsChange = (Object.keys(columns) as Array<keyof typeof columns>)
      .some((key) => JSON.stringify(row[key] ?? null) !== JSON.stringify(columns[key] ?? null));
    if (!nowUnread.length && !nowRead.length && !columnsChange) continue;
    // A new come-back time is announced when it passes; one that has passed already (an undo putting it back)
    // needs no announcement, since this change sends the thread anyway.
    const announced = state.comeBackAt !== row.comeBackAt
      ? { comeBackAnnounced: state.comeBackAt !== null && state.comeBackAt <= ctx.now() }
      : {};
    // Undoing an allow or a block counts a thread as changed since only when where it is changed (docs/contract.md).
    const moved = (["category", "screened", "done", "stack", "comeBackAt", "comeBackIfNoReply", "trashed"] as const)
      .some((key) => row[key] !== columns[key]);
    // A receipt's or an invoice's details go when its category changes (from a receipt to an invoice too: a refund
    // only makes sense on a receipt, so they are asked again), and when it leaves those categories a summary is due in
    // their place; a thread that has none and is a receipt or an invoice needs them. Either way the queue looks again.
    const leaving = isPayment(row.category) && !isPayment(state.category);
    const entering = isPayment(state.category) && row.category !== state.category;
    // A notification's event likewise, with the key that joins it to others: gone when it leaves `notification` (a
    // summary is due), none when it enters.
    const leavingNotice = row.category === "notification" && state.category !== "notification";
    const enteringNotice = state.category === "notification" && row.category !== "notification";
    const read = state.details?.category === state.category ? state.details : undefined;
    // Mail nobody answered, whose thread wasn't where the lists of answers would hold it when its time came, or of which
    // "No reply needed" was said, is looked at again once that changes (answers/settle.ts).
    const answerAgain = row.answer?.asked === null && row.answerLookAt === null && (moved || row.noAnswerFor !== (state.noAnswerFor ?? null));
    // A thread becoming a conversation is summarized again, so its task is asked (docs/contract.md, "Tasks").
    const enteringConversation = state.category === "conversation" && row.category !== "conversation";
    statements.push(ctx.db.update(threads).set({
      ...columns,
      ...announced,
      ...(row.gatePending && !state.screened && { gatePending: false }),
      ...((leaving || entering) && { payment: read?.payment ?? null }),
      ...((leavingNotice || enteringNotice) && { event: read?.event ?? null, eventKey: read?.eventKey ?? null }),
      ...((leaving || leavingNotice || enteringConversation) && { summaryDue: true }),
      ...((entering || enteringNotice) && read && { summaryDue: read.due || row.lastMessageAt !== read.lastMessageAt }),
      ...(state.category === "otp" && { summaryDue: false }),
      ...(answerAgain && { answerLookAt: ctx.now() }),
      version: sql`${threads.version} + 1`,
      ...(moved && { revision: sql`${threads.revision} + 1` }),
    }).where(eq(threads.id, threadId)));
    toUnread.push(...nowUnread);
    toRead.push(...nowRead);
    changed.add(threadId);
    // A state that names no task leaves the row's (`taskColumns`); one that ends the task served (null) is a change too.
    if (JSON.stringify(row.task ?? null) !== JSON.stringify("task" in columns ? columns.task ?? null : row.task ?? null)) {
      retasked.set(row.inboxId, [...retasked.get(row.inboxId) ?? [], threadId]);
    }
    answersAgain ||= answerAgain;
    // The AI's own categorize is summarized in the same pass (ai/process.ts): waking the queue for it would skip history's
    // pace (ai/runner.ts), so only someone else's decision wakes it.
    work ||= (leaving || entering || leavingNotice || enteringNotice || enteringConversation) && state.categorizedBy !== "ai";
  }
  if (changed.size === 0) return { rows, changed };
  if (toUnread.length) statements.push(ctx.db.update(messages).set({ unread: true }).where(inList(messages.id, toUnread)));
  if (toRead.length) statements.push(ctx.db.update(messages).set({ unread: false }).where(inList(messages.id, toRead)));
  await runBatch(ctx, statements);
  // The task served shows at the provider (Gmail's Tasks label): a change to it is written back, as a category's is by
  // the action that made it. Write-back compares, so a call that changes nothing there sends nothing.
  for (const [inboxId, threadIds] of retasked) ctx.hooks.writeBack({ inboxId, threadIds });
  if (answersAgain) ctx.hooks.timersChanged();
  if (work) ctx.aiQueue.wake();
  // Its sender picture follows its category and screening; a change raises the version once more.
  await settleThreadAvatars(ctx, changed);
  for (const [id, row] of await getThreads(ctx, [...changed])) rows.set(id, row);
  return { rows, changed };
}

/** A receipt or an invoice: its summary is its payment details. */
function isPayment(category: Category): boolean {
  return (PAYMENT_CATEGORIES as readonly Category[]).includes(category);
}

/**
 * A come-back time passed: only the version rises (not the revision, so it ends no undo), and the time is marked
 * announced. Clients that keep the higher version then take the thread again.
 */
export async function announceComeBack(ctx: Ctx, threadId: string): Promise<ThreadRow> {
  await ctx.db.update(threads).set({ version: sql`${threads.version} + 1`, comeBackAnnounced: true }).where(eq(threads.id, threadId));
  return requireThreadRow(ctx, threadId);
}

/** `thread.removed` for a thread that no longer exists at the provider; `thread.changed` otherwise, trashed too. */
export function emitThread(ctx: Ctx, row: ThreadRow): void {
  if (row.removed) ctx.emit({ type: "thread.removed", threadId: row.id, inboxId: row.inboxId });
  else ctx.emit({ type: "thread.changed", thread: toThread(row) });
}

/** The addresses blocked in an inbox, lower case. */
export async function blockedSenders(ctx: Ctx, inboxId: string): Promise<Set<string>> {
  const rows = await ctx.db.select({ email: senders.email }).from(senders)
    .where(and(eq(senders.inboxId, inboxId), eq(senders.status, "blocked")));
  return new Set(rows.map((row) => row.email));
}

/**
 * Whether the thread is out of Screening only because the server's own check let it skip it (`skippedScreening`) and
 * its sender still isn't let in. Mail written into it lets nobody in, and the AI never moves it to `conversation`.
 */
export async function skippedWhileUnknown(ctx: Ctx, row: ThreadRow): Promise<boolean> {
  if (row.screened || !row.skippedScreening) return false;
  return !row.sender || await senderStatus(ctx, row.inboxId, row.sender) !== "known";
}

export async function senderStatus(ctx: Ctx, inboxId: string, email: string): Promise<SenderStatus | null> {
  return (await senderRow(ctx, inboxId, email)).status;
}

/** A sender's standing and mark. No row means unknown, with no mark. */
export async function senderRow(ctx: Ctx, inboxId: string, email: string): Promise<{ status: SenderStatus | null; mark: string | null }> {
  const row = await ctx.db.select({ status: senders.status, mark: senders.mark }).from(senders)
    .where(and(eq(senders.inboxId, inboxId), eq(senders.email, email))).get();
  return { status: row?.status ?? null, mark: row?.mark ?? null };
}

/** Sets a sender's standing; null makes them unknown again. Returns the sender's new mark (null when unknown). */
export async function setSenderStatus(ctx: Ctx, inboxId: string, email: string, status: SenderStatus | null): Promise<string | null> {
  if ((await senderStatus(ctx, inboxId, email) === "blocked") !== (status === "blocked")) await answersAnew(ctx, inboxId, email);
  if (status === null) {
    await ctx.db.delete(senders).where(and(eq(senders.inboxId, inboxId), eq(senders.email, email)));
    await settleSenders(ctx, inboxId, [email]);
    return null;
  }
  const mark = ctx.id("snd");
  await ctx.db.insert(senders).values({ inboxId, email, status, updatedAt: ctx.now(), mark })
    .onConflictDoUpdate({ target: [senders.inboxId, senders.email], set: { status, updatedAt: ctx.now(), mark } });
  // A sender let in may now show their picture, a blocked one never does.
  await settleSenders(ctx, inboxId, [email]);
  return mark;
}

/**
 * Nobody waits for the answer of somebody they blocked, nor owes them one, until the block ends: who owes whom is worked
 * out anew (answers/settle.ts) on every recent thread they wrote in or were written to in.
 */
async function answersAnew(ctx: Ctx, inboxId: string, email: string): Promise<void> {
  const found = await ctx.db.update(threads).set({ answerLookAt: ctx.now() }).where(and(
    eq(threads.inboxId, inboxId),
    gt(threads.lastMessageAt, answersSince(ctx.now())),
    sql`EXISTS (SELECT 1 FROM ${messages} WHERE ${messages.threadId} = ${threads.id} AND (lower(json_extract(${messages.from}, '$.email')) = ${email}
      OR EXISTS (SELECT 1 FROM json_each(${messages.to}) WHERE lower(json_extract(value, '$.email')) = ${email})))`,
  )).returning({ id: threads.id });
  if (found.length) ctx.hooks.timersChanged();
}

/**
 * Lets addresses in: the inbox sent them mail, they wrote into a thread that isn't screened, or they are in the
 * first sync's history. Never lifts a block. Each gets a new mark, also when already let in, since that is
 * something else letting them in. A sender let in here for the first time is no longer screening anything: every
 * screened thread of theirs stops being screened (docs/contract.md, "Words"), with an event each, unless `unscreen` is
 * false (the first sync's history, where a person's filing under Screening stands). Returns the threads that changed,
 * for the caller to write back.
 */
export async function markKnown(ctx: Ctx, inboxId: string, emails: Iterable<string>, options: { unscreen?: boolean } = {}): Promise<string[]> {
  // The inbox's own address is never let in by itself: anyone can write it as From, so letting it in would let
  // every forgery of it past screening. A person may still let it in on purpose (`allow_sender`).
  const own = (await getInbox(ctx, inboxId))?.address.toLowerCase();
  const list = [...new Set([...emails].map((e) => e.toLowerCase()).filter((e) => e && e !== own))];
  if (!list.length) return [];
  const before = await ctx.db.select({ email: senders.email }).from(senders)
    .where(and(eq(senders.inboxId, inboxId), inList(senders.email, list)));
  const fresh = list.filter((email) => !before.some((row) => row.email === email));
  // In chunks within one batch (the upsert binds two parameters of its own), so they still land together.
  const rows = list.map((email) => ({ inboxId, email, status: "known" as const, updatedAt: ctx.now(), mark: ctx.id("snd") }));
  await runBatch(ctx, insertChunks(senders, rows, 2).map((chunk) => ctx.db.insert(senders).values(chunk)
    .onConflictDoUpdate({
      target: [senders.inboxId, senders.email],
      set: { mark: sql`excluded.mark`, updatedAt: ctx.now() },
      setWhere: eq(senders.status, "known"),
    })));
  const changed = options.unscreen === false ? [] : await unscreenSenders(ctx, inboxId, fresh);
  // Senders let in for the first time may now show their picture.
  await settleSenders(ctx, inboxId, fresh);
  return changed;
}

/** Every screened thread of these senders stops being screened. Returns the threads that changed. */
export async function unscreenSenders(ctx: Ctx, inboxId: string, emails: string[]): Promise<string[]> {
  if (!emails.length) return [];
  const rows = await ctx.db.select().from(threads).where(and(
    eq(threads.inboxId, inboxId),
    inList(threads.sender, emails),
    eq(threads.screened, true),
    eq(threads.removed, false),
  ));
  const states = await threadStates(ctx, rows);
  const saved = await saveThreadStates(ctx, rows.map((row) =>
    ({ threadId: row.id, state: { ...states.get(row.id)!, screened: false, screenedByMailbox: false } })));
  await retireUndo(ctx, [...saved.changed], ["screened"]);
  for (const id of saved.changed) emitThread(ctx, saved.rows.get(id)!);
  return [...saved.changed];
}
