// Sending drafts (docs/contract-sending.md): at once, held a few seconds so a send can be taken back, or at a time the
// person chose. The server holds them itself, so they go out with every app closed; its one timer (sync/engine.ts) wakes
// it for the next. Only a person sends.

import {
  SEND_LATE_MS, SEND_LATER_MAX_DAYS, ServiceError, type Caller, type Draft, type OutgoingMessage, type SendInput,
} from "@usualmail/core";
import { and, asc, eq, gt, isNotNull, lte } from "drizzle-orm";
import { drafts, messages, sentMessageIds, type DraftRow, type InboxRow, type MessageRow } from "../db/index.ts";
import { requireInbox, requirePerson } from "../service/access.ts";
import { act } from "../service/act.ts";
import type { Ctx } from "../service/context.ts";
import { announce, draftDeletions, requireDraft } from "../service/drafts.ts";
import { assertNotPaused } from "../service/inboxes.ts";
import { check, SendInputSchema } from "../service/schemas.ts";
import { getInbox, getThread, markKnown, runBatch } from "../service/store.ts";
import { sentKey } from "../sync/identity.ts";
import { errorMessage, parseTime } from "../util.ts";
import { assertFits, fileDeletions, filesOf, outgoingFiles } from "./files.ts";
import { sendAddress } from "./names.ts";
import { shownPictures, writeMail, writtenDate } from "./write.ts";

const DAY_MS = 24 * 60 * 60_000;

/** A draft marked `sending`, and when the person sent it (a held one: when they did, not when it went out). */
export interface Going {
  draft: DraftRow;
  askedAt: number;
}

export async function sendDraft(ctx: Ctx, caller: Caller, id: string, input: SendInput = {}): Promise<Draft> {
  const data = check(SendInputSchema, input, "Send");
  requirePerson(caller, "send mail");
  if (data.at !== undefined && data.undoSeconds !== undefined) throw new ServiceError("invalid", "Send: give at or undoSeconds, not both");
  const at = data.at !== undefined ? parseTime(data.at, "at") : data.undoSeconds !== undefined ? ctx.now() + data.undoSeconds * 1000 : null;
  if (at !== null && at > ctx.now() + SEND_LATER_MAX_DAYS * DAY_MS) {
    throw new ServiceError("invalid", `A mail can be sent at most ${SEND_LATER_MAX_DAYS} days ahead`);
  }
  const { going, held } = await ctx.lock.run(async () => {
    const row = await requireDraft(ctx, caller, id);
    if (row.state !== "draft" && row.state !== "failed") {
      throw new ServiceError("conflict", row.state === "queued" ? "This mail is already waiting to be sent" : `This draft is already ${row.state}`);
    }
    if (data.version !== undefined && data.version !== row.version) {
      throw new ServiceError("conflict", "This draft was changed since you saw it, so it wasn't sent. Read it again first");
    }
    if (row.to.length + row.cc.length + row.bcc.length === 0) throw new ServiceError("invalid", "A draft needs at least one recipient");
    const inbox = await requireInbox(ctx, caller, row.inboxId);
    assertNotPaused(inbox, "send mail");
    sendAddress(inbox, row.from);
    assertFits(ctx, (await filesOf(ctx, [row])).get(id)!);
    const sent = { ...row, sentBy: caller.actor, sentTz: data.tz ?? null };
    if (at !== null && at > ctx.now()) return { held: await hold(ctx, sent, at) };
    return { going: { draft: await start(ctx, sent), askedAt: ctx.now() } };
  });
  if (held) {
    ctx.hooks.timersChanged();
    return held;
  }
  return deliver(ctx, going!);
}

/** Queues a draft until `at`. Under the lock. */
function hold(ctx: Ctx, row: DraftRow, at: number): Promise<Draft> {
  return write(ctx, row, { state: "queued", sendAt: at, error: null, note: null }).then((next) => announce(ctx, next));
}

/** Marks a draft `sending` and says so. Under the lock. */
async function start(ctx: Ctx, row: DraftRow): Promise<DraftRow> {
  const next = await write(ctx, row, { state: "sending", sendAt: null, error: null, note: null });
  await announce(ctx, next);
  return next;
}

/** Stores a change of a draft's sending. */
async function write(ctx: Ctx, row: DraftRow, patch: Partial<DraftRow>): Promise<DraftRow> {
  const { next, statement } = change(ctx, row, patch);
  await statement;
  return next;
}

/** A change of a draft's sending, with a new version. Who sent it and their time zone are stored with it. */
function change(ctx: Ctx, row: DraftRow, patch: Partial<DraftRow>) {
  const fields = { sentBy: row.sentBy, sentTz: row.sentTz, ...patch, updatedAt: ctx.now(), version: row.version + 1 };
  return { next: { ...row, ...fields }, statement: ctx.db.update(drafts).set(fields).where(eq(drafts.id, row.id)) };
}

/** Takes a held send back: it is a draft again. Under the lock. */
export async function unsendDraft(ctx: Ctx, caller: Caller, id: string): Promise<Draft> {
  requirePerson(caller, "take a send back");
  const row = await requireDraft(ctx, caller, id);
  if (row.state === "sending") throw new ServiceError("conflict", "This mail is going out now, so it can't be taken back");
  if (row.state === "sent") throw new ServiceError("conflict", "This mail has been sent, so it can't be taken back");
  if (row.state !== "queued") throw new ServiceError("conflict", "This mail isn't waiting to be sent");
  const next = await write(ctx, row, { state: "draft", sendAt: null, sentBy: null, sentTz: null });
  ctx.hooks.timersChanged();
  return announce(ctx, next);
}

/** When the next held draft goes out, if any. */
export async function nextHeldSend(ctx: Ctx): Promise<number | null> {
  const row = await ctx.db.select({ at: drafts.sendAt }).from(drafts)
    .where(and(eq(drafts.state, "queued"), isNotNull(drafts.sendAt))).orderBy(asc(drafts.sendAt)).limit(1).get();
  return row?.at ?? null;
}

/**
 * Marks the held drafts that are due `sending`, by inbox, for `deliverAll`. One more than a day late (the server was
 * off), or whose inbox is paused, fails instead and says why.
 */
export function startDue(ctx: Ctx): Promise<Going[][]> {
  return ctx.lock.run(async () => {
    const rows = await ctx.db.select().from(drafts)
      .where(and(eq(drafts.state, "queued"), isNotNull(drafts.sendAt), lte(drafts.sendAt, ctx.now()))).orderBy(asc(drafts.sendAt), asc(drafts.id));
    const byInbox = new Map<string, Going[]>();
    for (const row of rows) {
      const inbox = await getInbox(ctx, row.inboxId);
      if (!inbox) continue;
      const reason = heldBack(ctx, row, inbox);
      if (reason) {
        await announce(ctx, await write(ctx, row, { state: "failed", sendAt: null, error: reason }));
        ctx.alerts.sendFailed(row);
        continue;
      }
      const going = { draft: await start(ctx, row), askedAt: row.updatedAt };
      byInbox.set(row.inboxId, [...(byInbox.get(row.inboxId) ?? []), going]);
    }
    return [...byInbox.values()];
  });
}

/** Sends what `startDue` marked: one after another within an inbox, inboxes side by side. */
export async function deliverAll(ctx: Ctx, due: Going[][]): Promise<void> {
  await Promise.all(due.map(async (list) => {
    for (const going of list) {
      await deliver(ctx, going).catch((error: unknown) => ctx.host.log.error(`Couldn't finish sending ${going.draft.id}: ${errorMessage(error)}`));
    }
  }));
}

/** Why a held draft that is due doesn't go out, or undefined when it does. */
function heldBack(ctx: Ctx, row: DraftRow, inbox: InboxRow): string | undefined {
  if (ctx.now() - row.sendAt! > SEND_LATE_MS) {
    const when = writtenDate(row.sendAt!, row.sentTz ?? ctx.host.timeZone ?? "UTC");
    return `This was to go out on ${when}, but the server wasn't running then. It wasn't sent: send it again if it still should go.`;
  }
  if (inbox.paused) return "This inbox was paused when this mail was to go out, so it wasn't sent. Resume the inbox and send it again.";
  return undefined;
}

/** Sends a draft marked `sending`, its inbox's connection held open until it is done. */
function deliver(ctx: Ctx, going: Going): Promise<Draft> {
  const work = handOver(ctx, going);
  ctx.hooks.sending(going.draft.inboxId, work);
  return work;
}

/** Hands the draft to the mailbox and records how that went. Outside the lock: a mailbox may take a while. */
async function handOver(ctx: Ctx, { draft, askedAt }: Going): Promise<Draft> {
  let outcome: { error: unknown } | { note?: string; key: string };
  try {
    const message = await outgoing(ctx, draft);
    const sent = await (await ctx.hooks.provider(draft.inboxId)).send(message);
    const said = sent.content ?? {
      text: message.text, html: message.html,
      attachments: (message.files ?? []).map((file) => ({ filename: file.filename, mimeType: file.mimeType, size: file.content.byteLength })),
    };
    const { from, to, cc, subject } = message;
    outcome = { key: await sentKey({ from, to, cc, subject, ...said }, sent.messageId), ...(sent.note && { note: sent.note }) };
  } catch (error) {
    outcome = { error };
  }
  const result = await ctx.lock.run(() => finish(ctx, draft, outcome));
  if (result.state !== "sent") return result;
  // The sent message joins its thread at the next sync.
  ctx.hooks.requestSync(draft.inboxId);
  await answered(ctx, draft, askedAt);
  return result;
}

/** What the mailbox is given: the address, the words in both forms, the files, and a reply's place in its conversation. */
async function outgoing(ctx: Ctx, draft: DraftRow): Promise<OutgoingMessage> {
  const inbox = await getInbox(ctx, draft.inboxId);
  if (!inbox) throw new Error("This inbox no longer exists");
  const parent = await messageById(ctx, draft.inReplyToMessageId);
  const original = await messageById(ctx, draft.forwardOf);
  if (draft.forwardOf && !original) throw new Error("The mail being forwarded is no longer here");
  const { text, html } = writeMail({
    body: draft.body,
    signature: inbox.signature,
    tz: draft.sentTz ?? ctx.host.timeZone ?? "UTC",
    ...(draft.quote && parent && { quote: parent }),
    ...(original && { forward: original }),
  });
  const files = await outgoingFiles(ctx, draft, shownPictures(html));
  const thread = draft.threadId ? await getThread(ctx, draft.threadId) : undefined;
  return {
    from: sendAddress(inbox, draft.from),
    to: draft.to,
    cc: draft.cc,
    bcc: draft.bcc,
    subject: draft.subject,
    text,
    html,
    ...(files.length > 0 && { files }),
    ...(parent?.messageId && { inReplyTo: parent.messageId, references: [...parent.references, parent.messageId] }),
    // A reply names its conversation, so the provider needn't search for it.
    ...(thread && { threadKey: thread.threadKey }),
  };
}

function messageById(ctx: Ctx, id: string | null): Promise<MessageRow | undefined> {
  return id ? ctx.db.select().from(messages).where(eq(messages.id, id)).get() : Promise.resolve(undefined);
}

/**
 * Records how sending went: `sent`, with the provider's note if it gave one, or `failed` with the error. A sent
 * draft with a note is kept for a day (its files aren't); one without is removed at once, after `draft.changed` says it
 * was sent. Under the lock.
 */
async function finish(ctx: Ctx, draft: DraftRow, outcome: { error: unknown } | { note?: string; key: string }): Promise<Draft> {
  if (!await getInbox(ctx, draft.inboxId)) throw new ServiceError("not_found", "This inbox was removed while its mail was being sent");
  if ("error" in outcome) {
    const failed = await announce(ctx, await write(ctx, draft, { state: "failed", error: errorMessage(outcome.error ?? "Sending failed") }));
    ctx.alerts.sendFailed(draft);
    return failed;
  }
  const { next: done, statement: sent } = change(ctx, draft, { state: "sent", note: outcome.note ?? null });
  await runBatch(ctx, [
    // What it carried has gone out; a sent draft is kept only to show its note.
    ...fileDeletions(ctx, [draft.id]),
    sent,
    // A copy of exactly this that comes back without the provider's evidence is still the inbox's own (sync/ingest.ts).
    // And the draft, which goes below, is known as sent when it is asked about again.
    ctx.db.insert(sentMessageIds).values({ inboxId: draft.inboxId, messageId: outcome.key, sentAt: ctx.now(), draftId: draft.id })
      .onConflictDoUpdate({ target: [sentMessageIds.inboxId, sentMessageIds.messageId], set: { sentAt: ctx.now(), draftId: draft.id } }),
  ]);
  // The inbox wrote to them: they are let in, and their screened threads go where they belong.
  const unscreened = await markKnown(ctx, draft.inboxId, [...draft.to, ...draft.cc, ...draft.bcc].map((a) => a.email));
  if (unscreened.length) ctx.hooks.writeBack({ inboxId: draft.inboxId, threadIds: unscreened });
  const result = await announce(ctx, done);
  if (done.note === null) {
    await runBatch(ctx, draftDeletions(ctx, [draft.id]));
    ctx.emit({ type: "draft.removed", draftId: draft.id, inboxId: draft.inboxId });
  } else {
    ctx.hooks.timersChanged();
  }
  return result;
}

/**
 * A reply went out: a thread that was on the "To reply" stack for it is done, as the person who sent it. Not when mail
 * came into the thread after they wrote: that is still to be read. The reply itself may be in the thread by now, as some
 * mailboxes show a sent mail before the server hears that it went.
 */
async function answered(ctx: Ctx, draft: DraftRow, askedAt: number): Promise<void> {
  if (!draft.threadId || draft.sentBy?.kind !== "person") return;
  const thread = await getThread(ctx, draft.threadId);
  if (thread?.stack !== "reply_later" || thread.trashed || thread.removed) return;
  if (thread.lastMessageAt > askedAt) {
    const newer = await ctx.db.select({ id: messages.id }).from(messages)
      .where(and(eq(messages.threadId, thread.id), eq(messages.outgoing, false), gt(messages.date, askedAt))).limit(1).get();
    if (newer) return;
  }
  try {
    await act(ctx, { actor: draft.sentBy }, { threadIds: [thread.id], action: { kind: "done" }, reason: "You answered it" });
  } catch (error) {
    ctx.host.log.error(`Couldn't mark ${thread.id} done after its reply: ${errorMessage(error)}`);
  }
}

/** How long the server remembers what it sent: copies come back within minutes, an app that was closed asks later. */
const SENT_IDS_KEPT_MS = 90 * DAY_MS;

/** At start: forgets what was sent more than 90 days ago. Under the lock. */
export async function pruneSentIds(ctx: Ctx): Promise<void> {
  await ctx.db.delete(sentMessageIds).where(lte(sentMessageIds.sentAt, ctx.now() - SENT_IDS_KEPT_MS));
}

/**
 * Whether the server itself sent exactly this from this inbox: `key` is the Message-ID with a hash of what was sent
 * (`sentKey` in sync/identity.ts). Rows written before the hash was added hold the Message-ID alone and match nothing.
 */
export async function sentByServer(ctx: Ctx, inboxId: string, key: string): Promise<boolean> {
  const row = await ctx.db.select({ id: sentMessageIds.messageId }).from(sentMessageIds)
    .where(and(eq(sentMessageIds.inboxId, inboxId), eq(sentMessageIds.messageId, key))).get();
  return row !== undefined;
}

/** The error a draft left `sending` by a stop carries once it has failed at the next start. */
export const STOPPED_WHILE_SENDING =
  "The server stopped while sending this draft, so it may have gone out. Check the Sent folder before sending it again.";

/**
 * At start: a draft still `sending` was being sent when the server stopped, and nobody knows whether it went out. It
 * becomes `failed` with an error that says so, and can then be changed, deleted or sent again like any failed draft.
 * Each sends `draft.changed`. Under the lock.
 */
export async function failStoppedSends(ctx: Ctx): Promise<void> {
  const rows = await ctx.db.select().from(drafts).where(eq(drafts.state, "sending"));
  for (const row of rows) {
    await announce(ctx, await write(ctx, row, { state: "failed", error: STOPPED_WHILE_SENDING, note: null }));
    ctx.alerts.sendFailed(row);
  }
}
