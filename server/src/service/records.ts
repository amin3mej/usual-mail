// The action history's rows: adding a record, changing one (its version goes up and an event goes out), and
// retiring undo when something later changes the same part of a thread. Callers hold `ctx.lock`.

import type { ActionInput, ActionKind, Actor } from "@usualmail/core";
import { and, eq, gt, inArray, ne, not, notInArray, sql } from "drizzle-orm";
import { actions, type ActionRow, type InboxRow } from "../db/index.ts";
import { inList, insertChunks } from "../db/params.ts";
import type { Ctx } from "./context.ts";
import { toRecord } from "./rows.ts";
import { groupsOf, kindsTouching, type Before, type Group } from "./state.ts";
import { getRecords, runBatch } from "./store.ts";

export interface NewRecord {
  inbox: InboxRow;
  threadId: string;
  action: ActionInput;
  actor: Actor;
  reason?: string;
  state: ActionRow["state"];
  undoable: boolean;
  silent?: boolean;
  before: Before;
  /** Shared with the other records of the same call, when it was about several threads. */
  batch?: string;
}

/** Stores a new record at version 1 and sends `action.recorded`. */
export async function insertRecord(ctx: Ctx, input: NewRecord): Promise<ActionRow> {
  return (await insertRecords(ctx, [input]))[0]!;
}

/** Stores new records, all or none, and sends `action.recorded` for each. */
export async function insertRecords(ctx: Ctx, inputs: readonly NewRecord[]): Promise<ActionRow[]> {
  const rows = inputs.map((input): ActionRow => ({
    id: ctx.id("act"),
    threadId: input.threadId,
    inboxId: input.inbox.id,
    action: input.action,
    kind: input.action.kind,
    actor: input.actor,
    actorKind: input.actor.kind,
    reason: input.reason ?? null,
    state: input.state,
    at: ctx.now(),
    undoneAt: null,
    undoable: input.undoable,
    error: null,
    silent: input.silent ?? false,
    note: null,
    before: input.before,
    batch: input.batch ?? null,
    version: 1,
  }));
  await runBatch(ctx, insertChunks(actions, rows).map((chunk) => ctx.db.insert(actions).values(chunk)));
  for (const row of rows) ctx.emit({ type: "action.recorded", record: toRecord(row) });
  return rows;
}

type RecordPatch = Partial<Pick<ActionRow, "state" | "at" | "undoneAt" | "undoable" | "error" | "before" | "silent" | "note" | "action" | "reason" | "batch">>;

/** Changes a record: its version goes up by one and `action.recorded` goes out. Returns it as it is now. */
export async function updateRecord(ctx: Ctx, id: string, patch: RecordPatch): Promise<ActionRow> {
  return (await updateRecords(ctx, [id], patch))[0]!;
}

/** Changes these records alike. Returns them as they are now, in the order named. */
export async function updateRecords(ctx: Ctx, ids: readonly string[], patch: RecordPatch): Promise<ActionRow[]> {
  if (ids.length === 0) return [];
  await ctx.db.update(actions).set({ ...patch, version: sql`${actions.version} + 1` }).where(inList(actions.id, ids));
  return emitRecords(ctx, ids);
}

/** `action.recorded` for records whose version was raised already. Returns them as they are now, in the order named. */
export async function emitRecords(ctx: Ctx, ids: readonly string[]): Promise<ActionRow[]> {
  const rows = await getRecords(ctx, ids);
  if (rows.length < ids.length) throw new Error("An action vanished while it was being changed");
  for (const row of rows) ctx.emit({ type: "action.recorded", record: toRecord(row) });
  return rows;
}

/**
 * Earlier applied records on these threads that touch any of `groups` can no longer be undone exactly, since
 * something later changed the same part. Each one changed gets a new version and an event. Allow and block are
 * left alone: they stay undoable until a later allow or block of the same sender (see `retireSenderUndo`). `except`
 * names the records of the change itself, and `batch` its call: what one call did is undone together, the newest first.
 */
export async function retireUndo(
  ctx: Ctx,
  threadIds: readonly string[],
  groups: readonly Group[],
  except: readonly string[] = [],
  batch?: string,
): Promise<void> {
  if (threadIds.length === 0 || groups.length === 0) return;
  const kinds = [...new Set(groups.flatMap((group) => kindsTouching(group)))] as ActionKind[];
  const rows = await ctx.db.select({ id: actions.id }).from(actions).where(and(
    inList(actions.threadId, threadIds),
    eq(actions.state, "applied"),
    eq(actions.undoable, true),
    inArray(actions.kind, kinds),
    notInArray(actions.kind, ["allow_sender", "block_sender"]),
    except.length ? not(inList(actions.id, except)) : undefined,
    batch ? sql`${actions.batch} IS NOT ${batch}` : undefined,
  ));
  await updateRecords(ctx, rows.map((row) => row.id), { undoable: false });
}

/** Whether the same call later changed the same part of this record's thread (a rule's next action), and that stands. */
export async function builtOnInBatch(ctx: Ctx, record: ActionRow): Promise<boolean> {
  if (record.batch === null) return false;
  const later = await ctx.db.select({ id: actions.id }).from(actions).where(and(
    eq(actions.batch, record.batch),
    eq(actions.threadId, record.threadId),
    eq(actions.state, "applied"),
    gt(actions.id, record.id),
    inArray(actions.kind, groupsOf(record.kind).flatMap(kindsTouching)),
  )).limit(1).get();
  return later !== undefined;
}

/** A later allow or block of this sender was applied: earlier allows and blocks of them can't be undone. */
export async function retireSenderUndo(ctx: Ctx, inboxId: string, email: string, except: string): Promise<void> {
  const rows = await ctx.db.select({ id: actions.id }).from(actions).where(and(
    eq(actions.inboxId, inboxId),
    eq(actions.state, "applied"),
    eq(actions.undoable, true),
    inArray(actions.kind, ["allow_sender", "block_sender"]),
    sql`json_extract(${actions.before}, '$.sender.email') = ${email}`,
    ne(actions.id, except),
  ));
  await updateRecords(ctx, rows.map((row) => row.id), { undoable: false });
}

/**
 * The provider added a note to a write-back this record caused: the record shows it (a later note replaces an
 * earlier one) and is never silent again.
 */
export async function noteRecord(ctx: Ctx, id: string, note: string): Promise<void> {
  const row = await ctx.db.select({ note: actions.note, silent: actions.silent }).from(actions).where(eq(actions.id, id)).get();
  if (!row || (row.note === note && !row.silent)) return;
  await updateRecord(ctx, id, { note, silent: false });
}
