// Drafts (docs/contract-sending.md): anyone with access to an inbox may write them; an agent may change or delete only
// drafts an agent wrote. Sending them, now or later, is in sending/queue.ts. A sent draft with a provider's note is kept
// for a day so the note can be shown; one without a note is removed once sent.

import { ServiceError, type Caller, type Draft, type DraftFile, type DraftFileInput, type DraftInput, type ListQuery, type Page } from "@usualmail/core";
import { and, asc, desc, eq, inArray, isNotNull, isNull, lte, notExists, or, sql, type SQL } from "drizzle-orm";
import { attachments, draftFiles, drafts, messages, sentMessageIds, threads, type DraftRow, type MessageRow } from "../db/index.ts";
import { inList } from "../db/params.ts";
import { assertFits, fileDeletions, filesOf, mailboxContent, storedContent, storeFile, toDraftFile } from "../sending/files.ts";
import { replyFrom, sendAddress } from "../sending/names.ts";
import { decodeCursor, encodeCursor, errorMessage, pageLimit, withoutNul } from "../util.ts";
import { isPerson, listScope, mayOpen, mayRead, requireInbox, requireLevel, requirePerson } from "./access.ts";
import type { Ctx } from "./context.ts";
import { assertNotPaused } from "./inboxes.ts";
import { keptWhere } from "./kept.ts";
import { publishedSecond, toDraft, wholeSecond } from "./rows.ts";
import { check, DraftInputSchema, ListQuerySchema } from "./schemas.ts";
import { getInbox, getThread, runBatch } from "./store.ts";

/** How long a sent draft with a note is kept, so its thread can show the note. */
export const SENT_NOTE_KEPT_MS = 24 * 60 * 60_000;

/** These drafts as clients get them, with their files. */
export async function draftsOut(ctx: Ctx, rows: readonly DraftRow[]): Promise<Draft[]> {
  const files = await filesOf(ctx, rows);
  return rows.map((row) => toDraft(row, files.get(row.id) ?? []));
}

/** Tells clients a draft changed, and answers with it. */
export async function announce(ctx: Ctx, row: DraftRow): Promise<Draft> {
  const [draft] = await draftsOut(ctx, [row]);
  ctx.emit({ type: "draft.changed", draft: draft! });
  return draft!;
}

/** Not an answer to mail kept from agents, nor such mail passed on: what an agent sees of drafts. Nothing to add for a person. */
function draftSeenBy(ctx: Ctx, caller: Caller): SQL | undefined {
  if (isPerson(caller)) return undefined;
  const one = { one: sql`1` };
  return and(
    notExists(ctx.db.select(one).from(threads).where(and(eq(threads.id, drafts.threadId), keptWhere()))),
    notExists(ctx.db.select(one).from(messages).innerJoin(threads, eq(threads.id, messages.threadId)).where(and(eq(messages.id, drafts.forwardOf), keptWhere()))),
  );
}

/** Drafts, held sends and failed ones, newest first by the whole second of `updatedAt`, equal times by id, descending. */
export async function listDrafts(ctx: Ctx, caller: Caller, input: ListQuery): Promise<Page<Draft>> {
  const query = check(ListQuerySchema, input, "Query");
  const scope = await listScope(ctx, caller, query.inboxId);
  if (scope.length === 0) return { items: [] };
  const limit = pageLimit(query.limit);
  const after = query.cursor ? decodeCursor(query.cursor) : undefined;
  const second = publishedSecond(drafts.updatedAt);
  const rows = await ctx.db.select().from(drafts).where(and(
    inList(drafts.inboxId, scope),
    inArray(drafts.state, ["draft", "queued", "failed"]),
    draftSeenBy(ctx, caller),
    after && sql`(${second} < ${after.at} OR (${second} = ${after.at} AND ${drafts.id} < ${String(after.tie)}))`,
  )).orderBy(desc(second), desc(drafts.id)).limit(limit + 1);
  const items = rows.slice(0, limit);
  const last = items.at(-1);
  return {
    items: await draftsOut(ctx, items),
    ...(rows.length > limit && last && { nextCursor: encodeCursor({ at: wholeSecond(last.updatedAt), tie: last.id }) }),
  };
}

/** One draft as it is now, for an app that didn't hear how a save or a send went. */
export async function oneDraft(ctx: Ctx, caller: Caller, id: string): Promise<Draft> {
  requirePerson(caller, "look up one draft");
  return (await draftsOut(ctx, [await requireDraft(ctx, caller, id)]))[0]!;
}

/** The draft, for whoever may see it. One that was sent is gone, and a person is told that it was. */
export async function requireDraft(ctx: Ctx, caller: Caller, id: string): Promise<DraftRow> {
  const row = await ctx.db.select().from(drafts).where(and(eq(drafts.id, id), draftSeenBy(ctx, caller))).get();
  const inbox = row && await getInbox(ctx, row.inboxId);
  if (row && inbox && mayRead(caller, inbox)) return row;
  if (!row && isPerson(caller) && await wasSent(ctx, id)) throw new ServiceError("conflict", "This mail has been sent");
  throw new ServiceError("not_found", "No such draft");
}

/** Whether this draft went out in the last 90 days (`pruneSentIds`). */
async function wasSent(ctx: Ctx, id: string): Promise<boolean> {
  return await ctx.db.select({ id: sentMessageIds.draftId }).from(sentMessageIds).where(eq(sentMessageIds.draftId, id)).get() !== undefined;
}

/**
 * An agent may change or delete only a draft that holds an agent's words, where it may write drafts; a person any. A draft
 * belongs to whoever changed it last, so no agent writes over what a person changed.
 */
async function assertMayChange(ctx: Ctx, caller: Caller, row: DraftRow, doing: string): Promise<void> {
  if (isPerson(caller)) return;
  requireLevel(caller, await requireInbox(ctx, caller, row.inboxId), "draft", `${doing} this draft`);
  if (row.createdBy.kind !== "agent") throw new ServiceError("needs_person", `Only a person can ${doing} a draft a person wrote or changed`);
}

/** A draft being sent, or held for sending, stays as it is. */
function assertOpen(row: DraftRow): void {
  if (row.state === "queued") throw new ServiceError("conflict", "This mail is waiting to be sent. Take it back before changing it");
  if (row.state === "sending" || row.state === "sent") throw new ServiceError("conflict", `This draft is ${row.state} and can't be changed`);
}

/** The message a draft answers or passes on, checked to be where the draft says and for the caller to see. */
async function related(ctx: Ctx, caller: Caller, data: DraftInput): Promise<{ answered?: MessageRow }> {
  if (data.threadId) {
    const thread = await getThread(ctx, data.threadId);
    if (!thread || thread.inboxId !== data.inboxId || !mayOpen(caller, thread)) throw new ServiceError("invalid", "threadId isn't a thread in this inbox");
  }
  if (data.forwardOf) {
    if (data.threadId || data.inReplyToMessageId) throw new ServiceError("invalid", "A forward starts its own conversation: leave threadId and inReplyToMessageId out");
    const original = await ctx.db.select({ inboxId: messages.inboxId, threadId: messages.threadId }).from(messages).where(eq(messages.id, data.forwardOf)).get();
    const thread = original?.inboxId === data.inboxId ? await getThread(ctx, original.threadId) : undefined;
    if (!thread || !mayOpen(caller, thread)) throw new ServiceError("invalid", "forwardOf isn't a message in this inbox");
  }
  if (!data.inReplyToMessageId) return {};
  const answered = await ctx.db.select().from(messages).where(eq(messages.id, data.inReplyToMessageId)).get();
  if (!answered || answered.threadId !== data.threadId) throw new ServiceError("invalid", "inReplyToMessageId must be a message in the draft's thread");
  return { answered };
}

export async function saveDraft(ctx: Ctx, caller: Caller, input: DraftInput): Promise<Draft> {
  const data = check(DraftInputSchema, input, "Draft");
  const inbox = await requireInbox(ctx, caller, data.inboxId);
  requireLevel(caller, inbox, "draft", "write this draft");
  const { answered } = await related(ctx, caller, data);
  const existing = data.id ? await requireDraft(ctx, caller, data.id) : undefined;
  if (existing) {
    await assertMayChange(ctx, caller, existing, "change");
    assertOpen(existing);
    if (data.version !== undefined && data.version !== existing.version) {
      throw new ServiceError("conflict", "This draft was changed since you saw it, so your words weren't put over it");
    }
    if (existing.inboxId !== data.inboxId && (existing.threadId || existing.forwardOf || data.threadId || data.forwardOf)) {
      throw new ServiceError("invalid", "A reply or a forward can't move to another inbox");
    }
  }
  const moved = existing !== undefined && existing.inboxId !== data.inboxId;
  const kept = moved ? undefined : existing;
  const from = data.from !== undefined ? sendAddress(inbox, data.from).email
    : kept ? kept.from : answered ? replyFrom(inbox, answered) : inbox.address.toLowerCase();
  const forwardOf = data.forwardOf ?? kept?.forwardOf ?? null;
  const fields = {
    inboxId: data.inboxId,
    threadId: data.threadId ?? null,
    inReplyToMessageId: data.inReplyToMessageId ?? null,
    from,
    to: data.to,
    cc: data.cc ?? [],
    bcc: data.bcc ?? [],
    // Without U+0000: SQLite would keep only what comes before it.
    subject: withoutNul(data.subject),
    body: withoutNul(data.body),
    quote: data.quote ?? kept?.quote ?? false,
    forwardOf,
    droppedFiles: kept && kept.forwardOf === forwardOf ? kept.droppedFiles : [],
    state: "draft" as const,
    error: null,
    note: null,
    sendAt: null,
    sentBy: null,
    sentTz: null,
    createdBy: caller.actor,
    updatedAt: ctx.now(),
  };
  if (existing) {
    const row: DraftRow = { ...existing, ...fields, version: existing.version + 1 };
    await ctx.db.update(drafts).set({ ...fields, version: row.version }).where(eq(drafts.id, existing.id));
    // Whoever saw only the inbox it left hears that it is gone there.
    if (moved) ctx.emit({ type: "draft.removed", draftId: existing.id, inboxId: existing.inboxId });
    return announce(ctx, row);
  }
  const row: DraftRow = { id: ctx.id("drf"), ...fields, createdAt: ctx.now(), version: 1 };
  await ctx.db.insert(drafts).values(row);
  return announce(ctx, row);
}

/** Deletes a draft with its files, and answers with what it was. A person deleting a held one cancels its send. */
export async function deleteDraft(ctx: Ctx, caller: Caller, id: string): Promise<DraftRow> {
  const row = await requireDraft(ctx, caller, id);
  await assertMayChange(ctx, caller, row, "delete");
  if (row.state === "sending") throw new ServiceError("conflict", "This draft is being sent");
  if (row.state === "queued" && !isPerson(caller)) throw new ServiceError("conflict", "A person sent this draft; it is waiting to go out");
  await runBatch(ctx, draftDeletions(ctx, [id]));
  ctx.emit({ type: "draft.removed", draftId: id, inboxId: row.inboxId });
  if (row.state === "queued") ctx.hooks.timersChanged();
  return row;
}

/** Statements that delete drafts with their files. */
export function draftDeletions(ctx: Ctx, ids: readonly string[]) {
  return [...fileDeletions(ctx, ids), ctx.db.delete(drafts).where(inList(drafts.id, ids))];
}

/** Adds a file to a draft (docs/contract-sending.md, "Files"). Under the lock. */
export async function addDraftFile(ctx: Ctx, caller: Caller, id: string, file: DraftFileInput): Promise<Draft> {
  const row = await requireDraft(ctx, caller, id);
  await assertMayChange(ctx, caller, row, "change");
  assertOpen(row);
  assertFits(ctx, [...(await filesOf(ctx, [row])).get(id)!, { size: file.content.byteLength }]);
  await storeFile(ctx, id, file);
  return changed(ctx, caller, row, {});
}

/** Takes a file off a draft: an added one is deleted, a forwarded mail's is left behind. Under the lock. */
export async function removeDraftFile(ctx: Ctx, caller: Caller, id: string, fileId: string): Promise<Draft> {
  const row = await requireDraft(ctx, caller, id);
  await assertMayChange(ctx, caller, row, "change");
  assertOpen(row);
  const file = (await filesOf(ctx, [row])).get(id)!.find((f) => f.id === fileId);
  if (!file) throw new ServiceError("not_found", "No such file on this draft");
  if (file.forwarded) return changed(ctx, caller, row, { droppedFiles: [...row.droppedFiles, fileId] });
  await runBatch(ctx, fileDeletions(ctx, [id], fileId));
  return changed(ctx, caller, row, {});
}

/** A change to a draft's files is a change to the draft: a new version, and a failed one is a draft again. */
async function changed(ctx: Ctx, caller: Caller, row: DraftRow, patch: Partial<DraftRow>): Promise<Draft> {
  const fields = { ...patch, createdBy: caller.actor, state: "draft" as const, error: null, note: null, updatedAt: ctx.now(), version: row.version + 1 };
  await ctx.db.update(drafts).set(fields).where(eq(drafts.id, row.id));
  return announce(ctx, { ...row, ...fields });
}

/** A draft file's bytes, with the draft it is on. Outside the lock: a forwarded mail's file comes from the mailbox. */
export async function draftFile(ctx: Ctx, caller: Caller, id: string, fileId: string): Promise<{ file: DraftFile; content: Uint8Array; draft: DraftRow }> {
  const row = await requireDraft(ctx, caller, id);
  const added = await ctx.db.select().from(draftFiles).where(and(eq(draftFiles.id, fileId), eq(draftFiles.draftId, id))).get();
  if (added) return { file: toDraftFile(added), content: await storedContent(ctx, added), draft: row };
  const original = row.forwardOf && !row.droppedFiles.includes(fileId)
    ? await ctx.db.select().from(attachments).where(and(eq(attachments.id, fileId), eq(attachments.messageId, row.forwardOf))).get()
    : undefined;
  if (!original) throw new ServiceError("not_found", "No such file on this draft");
  assertNotPaused(await requireInbox(ctx, caller, row.inboxId), "fetch files from its mailbox");
  try {
    return { file: toDraftFile(original), content: await mailboxContent(ctx, original), draft: row };
  } catch (error) {
    throw new ServiceError("provider_error", errorMessage(error));
  }
}

/** Whether a sent draft is still kept: it carries a note and was sent less than a day ago. */
export function keptSent(ctx: Ctx) {
  return and(eq(drafts.state, "sent"), isNotNull(drafts.note), sql`${drafts.updatedAt} > ${ctx.now() - SENT_NOTE_KEPT_MS}`);
}

/**
 * Removes sent drafts that are no longer kept: those whose day has passed, and any without a note (from a store
 * before the fourth revision kept every sent draft). Each sends `draft.removed`. Under the lock.
 */
export async function expireSentDrafts(ctx: Ctx): Promise<void> {
  const gone = await ctx.db.select({ id: drafts.id, inboxId: drafts.inboxId }).from(drafts).where(and(
    eq(drafts.state, "sent"),
    or(isNull(drafts.note), lte(drafts.updatedAt, ctx.now() - SENT_NOTE_KEPT_MS)),
  ));
  if (gone.length === 0) return;
  await runBatch(ctx, draftDeletions(ctx, gone.map((row) => row.id)));
  for (const row of gone) ctx.emit({ type: "draft.removed", draftId: row.id, inboxId: row.inboxId });
}

/** When the next kept sent draft is due to go, if any. */
export async function nextSentExpiry(ctx: Ctx): Promise<number | null> {
  const row = await ctx.db.select({ at: drafts.updatedAt }).from(drafts)
    .where(and(eq(drafts.state, "sent"), isNotNull(drafts.note))).orderBy(asc(drafts.updatedAt)).limit(1).get();
  return row ? row.at + SENT_NOTE_KEPT_MS : null;
}
