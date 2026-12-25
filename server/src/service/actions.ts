// The action engine: trust, proposals, applying with an exact before-state, undo, approve and reject. What becomes of
// an action the provider refuses is in refusals.ts. Callers hold `ctx.lock`.

import {
  NEEDS_PERSON,
  ServiceError,
  type ActionInput,
  type ActionKind,
  type Actor,
  type Caller,
  type ScreeningPass,
  type TrustLevel,
} from "@usualmail/core";
import { and, eq, ne } from "drizzle-orm";
import { actions, threads, type ActionRow, type InboxRow, type SenderStatus, type ThreadRow } from "../db/index.ts";
import type { Ctx } from "./context.ts";
import { categoryCorrection, dropCorrectionsOf, recordCorrections, taskCorrection } from "./corrections.ts";
import { builtOnInBatch, insertRecord, insertRecords, retireSenderUndo, retireUndo, updateRecord, updateRecords } from "./records.ts";
import { senderChanged, setSender } from "./senders.ts";
import {
  emitThread,
  getThread,
  getThreads,
  messageFlags,
  newestOf,
  saveThreadState,
  saveThreadStates,
  senderRow,
  senderStatus,
  setSenderStatus,
  threadState,
  threadStates,
} from "./store.ts";
import {
  allowState,
  applyAction,
  blockState,
  groupsOf,
  isSenderAction,
  decidedBy,
  recordedState,
  sameIn,
  stateOf,
  withGroups,
  type Before,
  type Group,
  type ThreadState,
} from "./state.ts";

const ALL_GROUPS: readonly Group[] = ["category", "screened", "done", "stack", "comeBack", "unread", "trashed", "task", "answer"];

/**
 * Whether an action by this actor is applied or only proposed. A person's own action is always applied, and so is
 * what a rule the person taught does (`taught`: the person's own instruction) and what the server's AI decides: trust
 * doesn't govern them. Trust governs outside agents and rules an agent made (docs/contract.md, "Trust").
 */
export function gate(actor: Actor, trust: TrustLevel, kind: ActionKind, taught = false): "applied" | "proposed" {
  if (actor.kind === "person" || actor.kind === "system" || actor.kind === "ai") return "applied";
  if (actor.kind === "rule" && taught) return "applied";
  if (NEEDS_PERSON.includes(kind)) return "proposed";
  return trust === "suggest" ? "proposed" : "applied";
}

/**
 * What a rule or an agent applies alone in an act_silently inbox is silent, and so is everything the server's AI
 * applies. A person's action never is.
 */
function silentFor(actor: Actor, trust: TrustLevel): boolean {
  if (actor.kind === "ai") return true;
  return (actor.kind === "rule" || actor.kind === "agent") && trust === "act_silently";
}

/** Why this action may not touch the thread now; undefined when it may. */
export function outOfReach(thread: ThreadRow, kind: ActionKind): string | undefined {
  if (thread.removed) return `${thread.id} is no longer in the mailbox`;
  if (thread.trashed && kind !== "trash") return `${thread.id} is in the trash. Undo the trash first.`;
}

/** Throws `conflict` for a thread the action may not touch now. */
export function assertActionable(thread: ThreadRow, kind: ActionKind): void {
  const why = outOfReach(thread, kind);
  if (why) throw new ServiceError("conflict", why);
}

interface Target {
  inbox: InboxRow;
  thread: ThreadRow;
}

interface Change {
  targetId: string;
  before: Before;
  /** The new state of every thread the action reaches. */
  after: Map<string, ThreadState>;
  sender?: { email: string; to: SenderStatus };
}

/** What an action would do to each of these threads, in their order. */
async function planChanges(ctx: Ctx, targets: readonly Target[], action: ActionInput, actor: Actor): Promise<Change[]> {
  if (isSenderAction(action.kind)) {
    const changes: Change[] = [];
    for (const { inbox, thread } of targets) changes.push(await planSenderChange(ctx, inbox, thread, action.kind));
    return changes;
  }
  const flags = await messageFlags(ctx, targets.map(({ thread }) => thread));
  return targets.map(({ thread }) => {
    const seen = flags.get(thread.id)!;
    const state = stateOf(thread, seen);
    // Deciding a category lets nobody in (docs/contract.md, "Rules and learning").
    const after = applyAction(state, action, ctx.now(), newestOf(seen), actor);
    return { targetId: thread.id, before: { threads: [{ id: thread.id, state }] }, after: new Map([[thread.id, after]]) };
  });
}

/** An allow or a block: the thread named and every other thread its sender began that it would change. */
async function planSenderChange(ctx: Ctx, inbox: InboxRow, thread: ThreadRow, kind: "allow_sender" | "block_sender"): Promise<Change> {
  const allow = kind === "allow_sender";
  if (!thread.sender) throw new ServiceError("invalid", `This thread has no sender to ${allow ? "allow" : "block"}`);
  const status = await senderStatus(ctx, inbox.id, thread.sender);
  const fromSender = await ctx.db.select().from(threads).where(and(
    eq(threads.inboxId, inbox.id),
    eq(threads.sender, thread.sender),
    eq(threads.removed, false),
    eq(threads.trashed, false),
    ne(threads.id, thread.id),
  ));
  const before: Before = { threads: [], sender: { email: thread.sender, status } };
  const after = new Map<string, ThreadState>();
  for (const [id, state] of await threadStates(ctx, [thread, ...fromSender])) {
    const next = allow ? allowState(state) : blockState(state);
    if (id !== thread.id && sameIn(ALL_GROUPS, state, next)) continue;
    before.threads.push({ id, state });
    after.set(id, next);
  }
  return { targetId: thread.id, before, after, sender: { email: thread.sender, to: allow ? "known" : "blocked" } };
}

function isNoop(change: Change, groups: readonly Group[]): boolean {
  if (change.sender && change.sender.to !== change.before.sender?.status) return false;
  return change.before.threads.every(({ id, state }) => sameIn(groups, state, change.after.get(id) ?? state));
}

/**
 * Who decided the category, and why. A `categorize` records who decided (also when only proposed); the AI gives no
 * reason and clears the one there was, and so does a person's own categorize without one, since the old reason was
 * someone else's. Any other action keeps who decided the category, and sets the reason when one is given. Reading,
 * marking unread and "No reply needed" decide nothing about where the thread is.
 */
function withDecision(state: ThreadState, actor: Actor, action: ActionInput, reason: string | undefined): ThreadState {
  if (action.kind === "read" || action.kind === "unread" || action.kind === "no_answer") return state;
  if (action.kind !== "categorize") return reason ? { ...state, reason } : state;
  const nextReason = actor.kind === "ai" ? null : reason ?? (actor.kind === "person" ? null : state.reason);
  return { ...state, ...(decidedBy(actor) ?? {}), reason: nextReason };
}

/** What one call does, by whom and why: the same for every thread it names. */
export interface Deed {
  action: ActionInput;
  actor: Actor;
  reason?: string;
  /** The actor is a rule the person taught (source `person` or `correction`): it applies whatever the trust. */
  taught?: boolean;
  /** What the call's records share, when it is about several threads (`ActionRecord.batch`). */
  batch?: string;
}

export interface PerformInput extends Deed, Target {
  /**
   * The server's AI categorized a thread at the screening gate (its sender isn't let in; not filed under Screening by
   * the mailbox). With `pass`, the kind of mail the server's own check confirmed, the thread stops being screened and
   * says why, its sender still not let in; with null it stays screened, whatever the category (docs/contract.md,
   * "Rules and learning").
   */
  gate?: { pass: ScreeningPass | null };
}

/**
 * Does one action to one thread under the trust table. Returns the new record (or the same open proposal),
 * or null when the action wouldn't change the thread: such an action gets no record.
 */
export async function perform(ctx: Ctx, input: PerformInput): Promise<ActionRow | null> {
  const { inbox, thread, gate: screening, ...deed } = input;
  return (await performTogether(ctx, deed, [{ inbox, thread, ...(screening && { gate: screening }) }]))[0]!;
}

/**
 * `perform` on several threads, each named once: a record or null for each, in their order. Allowing or blocking a
 * sender reaches all of their threads, so those go one thread after another, each found as the one before left it, and a
 * sender it was done to once has no thread left that it would change. `settled`, for a caller that comes with the same
 * deed several times, remembers those senders.
 */
export async function performAll(ctx: Ctx, deed: Deed, targets: readonly Target[], settled = new Set<string>()): Promise<Array<ActionRow | null>> {
  if (!isSenderAction(deed.action.kind)) return performTogether(ctx, deed, targets);
  const records: Array<ActionRow | null> = [];
  for (const { inbox, thread } of targets) {
    const sender = `${inbox.id} ${thread.sender}`;
    // Nothing to read their threads for. A trashed one isn't among those it reached, so it is looked at.
    if (settled.has(sender) && !thread.trashed) {
      assertActionable(thread, deed.action.kind);
      records.push(null);
      continue;
    }
    const record = await perform(ctx, { ...deed, inbox, thread: (await getThread(ctx, thread.id)) ?? thread });
    if (record?.state !== "proposed") settled.add(sender);
    records.push(record);
  }
  return records;
}

async function performTogether(ctx: Ctx, deed: Deed, targets: ReadonlyArray<Target & Pick<PerformInput, "gate">>): Promise<Array<ActionRow | null>> {
  const { action, actor } = deed;
  for (const { thread } of targets) assertActionable(thread, action.kind);
  if (action.kind === "come_back" && Date.parse(action.at) <= ctx.now()) {
    throw new ServiceError("invalid", "A come-back time must be in the future");
  }
  const changes = await planChanges(ctx, targets, action, actor);
  const records = new Map<string, ActionRow>();
  const applied: Commit[] = [];
  for (const [i, { inbox, thread, gate: screening }] of targets.entries()) {
    const change = changes[i]!;
    if (screening) screen(change, screening.pass);
    if (isNoop(change, groupsOf(action.kind))) continue;
    if (gate(actor, inbox.trust, action.kind, deed.taught) === "applied") applied.push({ inbox, change });
    else records.set(thread.id, await propose(ctx, { ...deed, inbox, thread }, change));
  }
  for (const [i, record] of (await commit(ctx, deed, applied)).entries()) records.set(applied[i]!.change.targetId, record);
  return targets.map(({ thread }) => records.get(thread.id) ?? null);
}

/** What the screening gate made of a thread the AI categorized there (`PerformInput.gate`). */
function screen(change: Change, pass: ScreeningPass | null): void {
  const before = change.before.threads[0]!.state;
  const after = change.after.get(change.targetId)!;
  change.after.set(change.targetId, pass
    ? { ...after, screened: false, screenedByMailbox: false, skippedScreening: pass }
    : { ...after, screened: before.screened, screenedByMailbox: before.screenedByMailbox, skippedScreening: before.skippedScreening ?? null });
}

async function propose(ctx: Ctx, input: Deed & Target, change: Change): Promise<ActionRow> {
  const { inbox, thread, action, actor, reason, batch } = input;
  const open = await ctx.db.select().from(actions)
    .where(and(eq(actions.threadId, thread.id), eq(actions.state, "proposed"), eq(actions.kind, action.kind)));
  const same = open.find((row) => JSON.stringify(row.action) === JSON.stringify(action));
  if (same) return same;
  // A proposal still says at once who decided and why, so the thread leaves the triage queue.
  const current = change.before.threads[0]!.state;
  const decided = withDecision(current, actor, action, reason);
  const saved = await saveThreadState(ctx, thread.id, decided);
  if (saved.version !== thread.version) emitThread(ctx, saved);
  return insertRecord(ctx, { inbox, threadId: thread.id, action, actor, reason, batch, state: "proposed", undoable: false, before: change.before });
}

interface Commit {
  inbox: InboxRow;
  change: Change;
  /** An approved proposal: updated instead of a new record. */
  existing?: ActionRow;
}

/** Carries out changes no two of which reach the same thread: a record for each, in their order. */
async function commit(ctx: Ctx, deed: Deed, commits: readonly Commit[]): Promise<ActionRow[]> {
  if (commits.length === 0) return [];
  const { action, actor, reason, batch } = deed;
  const groups = groupsOf(action.kind);
  const next = new Map<string, ThreadState>();
  for (const { change } of commits) {
    for (const { id, state } of change.before.threads) {
      const after = change.after.get(id) ?? state;
      next.set(id, id === change.targetId ? withDecision(after, actor, action, reason) : after);
    }
  }
  const saved = await saveThreadStates(ctx, [...next].map(([threadId, state]) => ({ threadId, state })));
  // Each thread's revision after the action, so undoing an allow or a block can tell which were changed since.
  const befores = commits.map(({ change }): Before => ({
    threads: change.before.threads.map(({ id, state }) => ({
      id, state: recordedState(action.kind, state), revision: saved.rows.get(id)!.revision, after: recordedState(action.kind, next.get(id)!),
    })),
  }));
  for (const [i, { inbox, change }] of commits.entries()) {
    if (!change.sender || !change.before.sender) continue;
    const mark = await setSenderStatus(ctx, inbox.id, change.sender.email, change.sender.to);
    befores[i]!.sender = { ...change.before.sender, mark };
  }
  // As they are now: letting a sender in or blocking them may have changed their picture since (`settleSenders`).
  const changed = isSenderAction(action.kind) ? await getThreads(ctx, [...saved.changed]) : saved.rows;
  for (const id of saved.changed) emitThread(ctx, changed.get(id)!);

  const fresh = await insertRecords(ctx, commits.flatMap(({ inbox, change, existing }, i) => (existing ? [] : [{
    inbox, threadId: change.targetId, action, actor, reason, batch, state: "applied" as const, undoable: true, before: befores[i]!, silent: silentFor(actor, inbox.trust),
  }])));
  const records: ActionRow[] = [];
  for (const [i, { existing }] of commits.entries()) {
    records.push(existing
      ? await updateRecord(ctx, existing.id, { state: "applied", at: ctx.now(), undoable: true, before: befores[i]!, error: null, silent: false })
      : fresh.shift()!);
  }

  for (const [i, { inbox, change }] of commits.entries()) {
    // A person or their agent overriding the AI's category or task: the corrections log (corrections.ts), written with
    // the record, so undoing the record takes the rows away.
    const { id, state } = change.before.threads.find((thread) => thread.id === change.targetId)!;
    await recordCorrections(ctx, [categoryCorrection(inbox.id, id, state, next.get(id)!, actor), taskCorrection(inbox.id, id, state, next.get(id)!, actor)], records[i]!.id);
    // A block began or ended: people's devices are told once its record exists, so the item says who blocked.
    if (change.sender && change.before.sender && (change.before.sender.status === "blocked") !== (change.sender.to === "blocked")) {
      await senderChanged(ctx, inbox.id, change.sender.email);
    }
  }

  // An earlier action on the same parts of these threads can no longer be undone exactly; nor an earlier
  // allow or block of the same sender, once this one is an allow or a block.
  await retireUndo(ctx, [...next.keys()], groups, records.map((record) => record.id), batch);
  for (const [i, { inbox, change }] of commits.entries()) {
    if (change.sender) await retireSenderUndo(ctx, inbox.id, change.sender.email, records[i]!.id);
    const { id, kind } = records[i]!;
    ctx.hooks.writeBack({ inboxId: inbox.id, threadIds: change.before.threads.map((thread) => thread.id), record: { id, kind } });
  }
  if (groups.includes("comeBack") || groups.includes("trashed")) ctx.hooks.timersChanged();
  return records;
}

// --- Undo ------------------------------------------------------------------------------------------------

/** Whether this caller could have applied the opposite itself, and so may undo the action. */
export function assertMayUndo(caller: Caller, record: Pick<ActionRow, "kind">, inbox: InboxRow): void {
  if (caller.actor.kind === "person") return;
  if (gate(caller.actor, inbox.trust, record.kind) !== "applied") {
    throw new ServiceError("needs_person", "Only a person can undo this here");
  }
}

/**
 * Whether a thread the record changed is put back. An allow or a block changes every thread from a sender, so it
 * puts back only threads nobody changed since: their revision is still the one the action left. A come-back time
 * passing raises only the version, so it doesn't count. Other actions are retired as soon as a later change
 * touches what they changed, so their thread is always put back.
 */
export function putsBack(record: ActionRow, row: ThreadRow, revision: number | undefined): boolean {
  if (!isSenderAction(record.kind)) return true;
  return revision !== undefined && row.revision === revision;
}

/**
 * The sender as the record found them, put back: always for an allow or a block, which are about the sender. A record
 * from before the fifth revision whose move out of Screening let the sender in puts them back only while nothing
 * else has let them in or blocked them since. Returns the sender as they were before this, or undefined when they
 * were left alone.
 */
export async function restoreSender(ctx: Ctx, record: ActionRow): Promise<Before["sender"]> {
  const saved = record.before.sender;
  if (!saved) return undefined;
  const current = await senderRow(ctx, record.inboxId, saved.email);
  if (!isSenderAction(record.kind) && (saved.mark === undefined || current.mark !== saved.mark)) return undefined;
  await setSender(ctx, record.inboxId, saved.email, saved.status);
  return { email: saved.email, status: current.status };
}

/** Puts the record's threads back as they were. The record becomes `undone`. */
export async function undoRecord(ctx: Ctx, caller: Caller, record: ActionRow): Promise<ActionRow> {
  if (record.state !== "applied") throw new ServiceError("conflict", `This action is ${record.state}, so there is nothing to undo`);
  if (!record.undoable) throw new ServiceError("conflict", "This action can no longer be undone");
  if (await builtOnInBatch(ctx, record)) throw new ServiceError("conflict", "The rule changed the same thing again after this: undo that first");
  return (await undoTogether(ctx, caller, [record]))[0]!;
}

/**
 * `undoRecord` for records of one batch that can be undone, the newest first. A rule does several things to a thread in
 * one batch: those are undone in rounds, each finding the thread as the one before left it. Putting a sender back as
 * they were may change what the next record finds too, so allows and blocks are undone one after another.
 */
export async function undoRecords(ctx: Ctx, caller: Caller, records: readonly ActionRow[]): Promise<ActionRow[]> {
  const undone: ActionRow[] = [];
  for (const round of rounds(records.filter((record) => !isSenderAction(record.kind)))) undone.push(...await undoTogether(ctx, caller, round, true));
  for (const record of records) if (isSenderAction(record.kind)) undone.push(...await undoTogether(ctx, caller, [record], true));
  return undone;
}

/** Records in their order, no two in one round about the same thread. */
function rounds(records: readonly ActionRow[]): ActionRow[][] {
  const all: ActionRow[][] = [];
  const next = new Map<string, number>();
  for (const record of records) {
    const round = next.get(record.threadId) ?? 0;
    (all[round] ??= []).push(record);
    next.set(record.threadId, round + 1);
  }
  return all;
}

/** Records no two of which changed the same thread. `whole`: all of their batch is taken back. */
async function undoTogether(ctx: Ctx, caller: Caller, records: readonly ActionRow[], whole = false): Promise<ActionRow[]> {
  if (records.length === 0) return [];
  const rows = await getThreads(ctx, records.flatMap((record) => record.before.threads.map(({ id }) => id)));
  const states = await threadStates(ctx, [...rows.values()]);
  const next: Array<{ threadId: string; state: ThreadState }> = [];
  const corrections: Parameters<typeof recordCorrections>[1][number][] = [];
  const back = records.map((record): Before => {
    const preUndo: Before = { threads: [] };
    for (const { id, state: before, revision } of record.before.threads) {
      const row = rows.get(id);
      if (!row || row.removed || !putsBack(record, row, revision)) continue;
      const current = states.get(id)!;
      const state = undoneState(caller, record, id, current, before, whole);
      preUndo.threads.push({ id, state: current });
      next.push({ threadId: id, state });
      // Undoing the AI's category corrects it (docs/contract-ai.md, "Records and correcting"): the corrections log.
      if (id === record.threadId && record.kind === "categorize" && record.actorKind === "ai") {
        corrections.push(categoryCorrection(record.inboxId, id, current, state, caller.actor));
      }
    }
    return preUndo;
  });
  const saved = await saveThreadStates(ctx, next);
  for (const id of saved.changed) emitThread(ctx, saved.rows.get(id)!);
  await recordCorrections(ctx, corrections);
  const ids = records.map((record) => record.id);
  // Undoing a person's or an agent's own correction takes it out of the log: it never stood.
  await dropCorrectionsOf(ctx, ids);
  for (const [i, record] of records.entries()) {
    const sender = await restoreSender(ctx, record);
    if (sender) back[i]!.sender = sender;
  }
  // One taken back alone leaves its batch: what is still in an undone batch was taken back with all of it (rule-mail.ts).
  const undone = await updateRecords(ctx, ids, { state: "undone", undoneAt: ctx.now(), undoable: false, error: null, ...(!whole && { batch: null }) });
  for (const [i, { inboxId, id, kind }] of records.entries()) {
    ctx.hooks.writeBack({ inboxId, threadIds: back[i]!.threads.map((thread) => thread.id), record: { id, kind }, undo: back[i]! });
  }
  const groups = new Set(records.flatMap((record) => groupsOf(record.kind)));
  if (groups.has("comeBack") || groups.has("trashed")) ctx.hooks.timersChanged();
  return undone;
}

/** A thread the record changed, as undoing the record leaves it. */
function undoneState(caller: Caller, record: ActionRow, id: string, current: ThreadState, before: ThreadState, whole: boolean): ThreadState {
  const next = withGroups(groupsOf(record.kind), current, before, record.at);
  if (id !== record.threadId) return next;
  if (whole && record.actorKind === "rule") {
    // A rule tried on the mail already here and taken back whole decided nothing, and neither did taking it back: else
    // the next rule would find every one of these threads sorted by hand (docs/contract-rules.md).
    const decider = { categorizedBy: before.categorizedBy, categorizedByActor: before.categorizedByActor ?? null };
    return { ...next, ...(record.kind === "categorize" && decider), need: before.need, reason: before.reason };
  }
  const same = caller.actor.kind === record.actorKind;
  if (record.kind !== "categorize") return same ? { ...next, need: before.need, reason: before.reason } : next;
  // Undoing a category decides it: whoever undid it has, so the AI doesn't decide it again (docs/contract.md, "Actions
  // and undo").
  return {
    ...next,
    ...(decidedBy(caller.actor) ?? { categorizedBy: before.categorizedBy, categorizedByActor: before.categorizedByActor ?? null }),
    need: before.need,
    reason: same ? before.reason : null,
  };
}

// --- Approve and reject ----------------------------------------------------------------------------------

/** Throws `conflict` when the thread changed since the proposal, in the parts the action touches. */
export async function assertFresh(ctx: Ctx, record: ActionRow, thread: ThreadRow | undefined): Promise<void> {
  if (!thread || thread.removed) throw new ServiceError("conflict", "The thread is no longer in the mailbox");
  if (thread.trashed && record.kind !== "trash") throw new ServiceError("conflict", "The thread is in the trash");
  const before = record.before.threads.find((t) => t.id === record.threadId)?.state;
  const current = await threadState(ctx, thread);
  if (!before || !sameIn(groupsOf(record.kind), current, before)) {
    throw new ServiceError("conflict", `The thread changed since this was proposed (${record.id})`);
  }
  if (isSenderAction(record.kind) && record.before.sender) {
    const now = await senderStatus(ctx, record.inboxId, record.before.sender.email);
    if (now !== record.before.sender.status) throw new ServiceError("conflict", `The sender's standing changed since this was proposed (${record.id})`);
  }
}

export async function approveRecord(ctx: Ctx, inbox: InboxRow, record: ActionRow): Promise<ActionRow> {
  const thread = await getThread(ctx, record.threadId);
  if (!thread) throw new ServiceError("conflict", "The thread is no longer in the mailbox");
  const [change] = await planChanges(ctx, [{ inbox, thread }], record.action, record.actor);
  const deed = { action: record.action, actor: record.actor, reason: record.reason ?? undefined };
  return (await commit(ctx, deed, [{ inbox, change: change!, existing: record }]))[0]!;
}

export async function rejectRecord(ctx: Ctx, record: ActionRow): Promise<ActionRow> {
  return updateRecord(ctx, record.id, { state: "rejected" });
}
