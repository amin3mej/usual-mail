// A mailbox that keeps each message in one folder, with labels beside it (Outlook; docs/contract-sync.md, "Outlook"). A
// move there is of that one message, and the folder it is in may be the person's own filing. So a thread's mail doesn't
// go in and out of the inbox together, as Gmail's label lets it: what comes back with the thread is what the server took
// out, and it goes back to the folder it was taken from. The rest stays where it is. Runs under `ctx.lock`.

import type { ProviderKind, ProviderOp, ProviderPlacement } from "@usualmail/core";
import { and, eq } from "drizzle-orm";
import { messages, type MessageRow } from "../db/index.ts";
import type { Ctx } from "../service/context.ts";
import { retireUndo } from "../service/records.ts";
import { doneState } from "../service/state.ts";
import { getThread, saveThreadState, threadState } from "../service/store.ts";

/** Whether the provider keeps each message in one folder with labels beside it, so messages move one by one. */
export function movesAlone(provider: ProviderKind): boolean {
  return provider === "outlook";
}

function inInbox(placement: ProviderPlacement): boolean {
  return placement.inInbox && !placement.trashed && !placement.spam;
}

/**
 * Which of a thread's incoming mail (oldest first) is in the inbox while the thread belongs there: what is there now and
 * what the server took out of it (`messages.returns`). When that is none, its newest: the thread was archived or filed in
 * Outlook, and the person brought it back here. Never what is in spam or was left in the trash.
 */
export function inboxMail(incoming: ReadonlyArray<Pick<MessageRow, "id" | "placement" | "returns" | "leftInTrash">>): Set<string> {
  const possible = incoming.filter((m) => !m.placement.spam && !m.leftInTrash);
  const there = possible.filter((m) => inInbox(m.placement) || m.returns);
  return new Set((there.length ? there : possible.slice(-1)).map((m) => m.id));
}

/** What a move the server made leaves on the message: whether it returns to the inbox with its thread, and its folder. */
export function movedHere(row: Pick<MessageRow, "placement" | "returns">, op: ProviderOp, from: string | undefined): Partial<MessageRow> {
  const folder = from !== undefined && { folder: from };
  if (op.op === "trash") return { returns: row.returns || row.placement.inInbox, ...folder };
  if (op.op !== "place" && op.op !== "untrash") return {};
  return op.inInbox ? { returns: false, ...folder } : { returns: row.returns || (op.op === "place" && row.placement.inInbox), ...folder };
}

/** Whether the mailbox itself moved a message into or out of the inbox, the trash or spam. */
export function relocated(before: ProviderPlacement, after: ProviderPlacement): boolean {
  return before.trashed !== after.trashed || before.spam !== after.spam || inInbox(before) !== inInbox(after);
}

/** The mailbox brought a thread back by one message: what the server had taken out of the inbox stays where it is. */
export async function leaveOthersOut(ctx: Ctx, threadId: string): Promise<void> {
  await ctx.db.update(messages).set({ returns: false }).where(and(eq(messages.threadId, threadId), eq(messages.returns, true)));
}

/** Whether any of a thread's incoming mail is in the inbox. */
export async function anyInInbox(ctx: Ctx, threadId: string): Promise<boolean> {
  const rows = await ctx.db.select({ placement: messages.placement }).from(messages)
    .where(and(eq(messages.threadId, threadId), eq(messages.outgoing, false)));
  return rows.some((row) => inInbox(row.placement));
}

/** The last of a thread's mail in the inbox is gone from the mailbox: done here, as when it is archived there. */
export async function doneWhenOut(ctx: Ctx, threadId: string): Promise<void> {
  const row = await getThread(ctx, threadId);
  if (!row || row.removed || row.done || row.trashed || row.keptOut || await anyInInbox(ctx, threadId)) return;
  await saveThreadState(ctx, threadId, doneState(await threadState(ctx, row)));
  await retireUndo(ctx, [threadId], ["done", "stack", "comeBack"]);
}
