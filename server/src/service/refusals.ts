// When the provider refuses what an action or an undo asked of it: the record says so, and its threads go back to how
// they were, in each part nothing has changed since. Callers hold `ctx.lock`.

import { and, eq, gt } from "drizzle-orm";
import { actions, type ActionRow, type ThreadRow } from "../db/index.ts";
import { putsBack, restoreSender } from "./actions.ts";
import type { Ctx } from "./context.ts";
import { dropCorrectionsOf } from "./corrections.ts";
import { updateRecord } from "./records.ts";
import { setSender } from "./senders.ts";
import { groupsOf, isSenderAction, sameIn, WHERE, withGroups, type Before, type Group, type ThreadState } from "./state.ts";
import { emitThread, getRecord, getThread, saveThreadState, threadState } from "./store.ts";

/**
 * Puts a thread's parts back to `to`, but only the parts still as `left` has them: a part something changed
 * since (a later action, a change at the provider) keeps that later change. Who decided and why go back too when
 * every part did. Returns the parts that were left alone.
 */
async function putBackUnchanged(
  ctx: Ctx,
  row: ThreadRow,
  groups: readonly Group[],
  left: ThreadState | undefined,
  to: ThreadState,
  decision: boolean,
): Promise<{ saved: ThreadRow; kept: Group[] }> {
  const current = await threadState(ctx, row);
  const parts = left ? groups.filter((group) => sameIn([group], current, left)) : groups;
  const kept = groups.filter((group) => !parts.includes(group));
  let next = withGroups(parts, current, to);
  if (decision && kept.length === 0) {
    next = { ...next, categorizedBy: to.categorizedBy, categorizedByActor: to.categorizedByActor ?? null, need: to.need, reason: to.reason };
  }
  const saved = await saveThreadState(ctx, row.id, next);
  if (saved.version !== row.version) emitThread(ctx, saved);
  return { saved, kept };
}

/**
 * A record that failed never happened. Later applied records that changed a part it changed found that part as
 * it left it; they now remember the part as it was before it, so their undo or failure puts it back there.
 * `before` isn't part of a record as clients see it, so nothing is sent.
 */
async function rebaseLater(ctx: Ctx, record: ActionRow, threadId: string, kept: Group[], left: ThreadState, to: ThreadState): Promise<void> {
  if (kept.length === 0) return;
  const later = await ctx.db.select().from(actions).where(and(
    eq(actions.inboxId, record.inboxId),
    eq(actions.state, "applied"),
    gt(actions.id, record.id),
  ));
  for (const other of later) {
    let touched = false;
    const threads = other.before.threads.map((entry) => {
      if (entry.id !== threadId) return entry;
      const parts = kept.filter((group) => groupsOf(other.kind).includes(group) && sameIn([group], entry.state, left));
      if (parts.length === 0) return entry;
      touched = true;
      return { ...entry, state: withGroups(parts, entry.state, to) };
    });
    if (touched) await ctx.db.update(actions).set({ before: { ...other.before, threads } }).where(eq(actions.id, other.id));
  }
}

/**
 * The provider refused to carry out this record: it becomes `failed` (and never silent) and its threads are put back, in
 * each part nothing has changed since. A part a later action changed keeps that change, and that action now remembers the
 * part as it was before the failed one.
 */
export async function failRecord(ctx: Ctx, recordId: string, error: string): Promise<void> {
  const record = await getRecord(ctx, recordId);
  if (!record || record.state !== "applied") return;
  const groups = groupsOf(record.kind);
  for (const { id: threadId, state: before, revision, after } of record.before.threads) {
    const row = await getThread(ctx, threadId);
    if (!row || !putsBack(record, row, revision)) continue;
    const { kept } = await putBackUnchanged(ctx, row, groups, after, before, threadId === record.threadId);
    if (after) await rebaseLater(ctx, record, threadId, kept, after, before);
  }
  await restoreSender(ctx, record);
  await dropCorrectionsOf(ctx, [recordId]);
  await updateRecord(ctx, recordId, { state: "failed", undoable: false, error, silent: false });
  if (groups.includes("comeBack")) ctx.hooks.timersChanged();
}

/**
 * The provider refused an undo: the threads go back to how they were before it, in each part nothing has changed
 * since the undo, and the record stays applied with the error. It stays undoable, so the person can try again,
 * unless a later action changed a part it changed (then that action keeps its change and remembers the part as it
 * was before the undo). It is never silent again. The record's revisions and the sender's mark are taken afresh,
 * so the next undo still finds the threads unchanged.
 */
export async function failUndo(ctx: Ctx, recordId: string, preUndo: Before, error: string): Promise<void> {
  const record = await getRecord(ctx, recordId);
  if (!record || record.state !== "undone") return;
  const groups = groupsOf(record.kind);
  const revisions = new Map<string, number>();
  let overtaken = false;
  for (const { id, state } of preUndo.threads) {
    const row = await getThread(ctx, id);
    if (!row) continue;
    // The undo left each part as the record found it.
    const entry = record.before.threads.find((item) => item.id === id);
    const left = entry?.state;
    const { saved, kept } = await putBackUnchanged(ctx, row, groups, left, state, id === record.threadId);
    if (left && kept.length) {
      overtaken = true;
      await rebaseLater(ctx, record, id, kept, left, state);
    }
    // Only a thread that is again where the action left it counts as unchanged for the next undo; one changed
    // since the undo keeps its old revision, so undoing an allow or a block again leaves it alone.
    const back = kept.length === 0 && (!entry?.after || sameIn(WHERE, await threadState(ctx, saved), entry.after));
    if (back) revisions.set(id, saved.revision);
  }
  const before: Before = {
    ...record.before,
    threads: record.before.threads.map((t) => (revisions.has(t.id) ? { ...t, revision: revisions.get(t.id)! } : t)),
  };
  if (preUndo.sender && record.before.sender) {
    const mark = await setSender(ctx, record.inboxId, preUndo.sender.email, preUndo.sender.status);
    before.sender = { ...record.before.sender, mark };
  }
  await updateRecord(ctx, recordId, {
    state: "applied",
    undoneAt: null,
    // Allow and block stay undoable whatever happened to their threads since.
    undoable: !overtaken || isSenderAction(record.kind),
    silent: false,
    before,
    error: `Undo failed at the provider: ${error}`,
  });
  if (groups.includes("comeBack")) ctx.hooks.timersChanged();
}
