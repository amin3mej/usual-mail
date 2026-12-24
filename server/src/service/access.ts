// Who may see and do what. A person sees every inbox; an agent sees an inbox only when it was given it and the inbox's
// agentAccess is on, may do there what its level allows, and never sees a thread that is kept from agents (kept.ts).
// Anything an agent can't see answers `not_found`; what its level doesn't allow, `needs_person`.

import { ServiceError, type AgentLevel, type Caller } from "@usualmail/core";
import { asc, eq, type SQL } from "drizzle-orm";
import { inboxes, type InboxRow, type ThreadRow } from "../db/index.ts";
import type { Ctx } from "./context.ts";
import { agentsMaySee, isKept, type KeptParts } from "./kept.ts";
import { getInbox, getThreads } from "./store.ts";

export function isPerson(caller: Caller): boolean {
  return caller.actor.kind === "person";
}

export function requirePerson(caller: Caller, what: string): void {
  if (!isPerson(caller)) throw new ServiceError("needs_person", `Only a person can ${what}`);
}

/** Whether the caller may see this inbox, from the cached agentAccess flags. */
export function canSee(ctx: Ctx, caller: Caller, inboxId: string): boolean {
  if (!ctx.agentAccess.has(inboxId)) return false;
  if (caller.inboxIds && !caller.inboxIds.includes(inboxId)) return false;
  return isPerson(caller) || ctx.agentAccess.get(inboxId) === true;
}

export function mayRead(caller: Caller, inbox: InboxRow): boolean {
  if (caller.inboxIds && !caller.inboxIds.includes(inbox.id)) return false;
  return isPerson(caller) || inbox.agentAccess;
}

/** Whether the caller may see a thread in an inbox it may read: a person always, an agent not one kept from agents. */
export function mayOpen(caller: Caller, thread: KeptParts): boolean {
  return isPerson(caller) || !isKept(thread);
}

/** The same as a condition on `threads`, for lists, counts and searches; nothing to add for a person. */
export function seenBy(caller: Caller): SQL | undefined {
  return isPerson(caller) ? undefined : agentsMaySee();
}

/** What an agent may do in an inbox (docs/contract-agents.md); null where it was given nothing. */
export function levelIn(caller: Caller, inboxId: string): AgentLevel | null {
  if (caller.inboxIds && !caller.inboxIds.includes(inboxId)) return null;
  // An agent made before 0.4.0, or by a code that names no level, acts in each of its inboxes.
  return caller.levels?.[inboxId] ?? "act";
}

/** Refuses an agent what its level in this inbox doesn't allow; `what` ends "so a person has to …". Never a person. */
export function requireLevel(caller: Caller, inbox: Pick<InboxRow, "id" | "name">, needed: "draft" | "act", what: string): void {
  if (isPerson(caller)) return;
  const level = levelIn(caller, inbox.id);
  if (level === "act" || (level === "draft" && needed === "draft")) return;
  const may = level === "draft" ? "read mail and write drafts" : "read mail";
  throw new ServiceError("needs_person", `This agent may only ${may} in ${inbox.name}, so a person has to ${what}`);
}

/** Every inbox id the caller may see, in the inbox list's order. */
export async function visibleInboxIds(ctx: Ctx, caller: Caller): Promise<string[]> {
  const rows = await ctx.db.select().from(inboxes).orderBy(asc(inboxes.position), asc(inboxes.id));
  return rows.filter((row) => mayRead(caller, row)).map((row) => row.id);
}

/** The inboxes a list covers: one the caller names (which must be visible) or all visible ones. */
export async function listScope(ctx: Ctx, caller: Caller, inboxId: string | undefined): Promise<string[]> {
  if (inboxId !== undefined) return [(await requireInbox(ctx, caller, inboxId)).id];
  return visibleInboxIds(ctx, caller);
}

export async function requireInbox(ctx: Ctx, caller: Caller, id: string): Promise<InboxRow> {
  const inbox = await getInbox(ctx, id);
  if (!inbox || !mayRead(caller, inbox)) throw new ServiceError("not_found", "No such inbox");
  return inbox;
}

export async function requireThread(ctx: Ctx, caller: Caller, id: string): Promise<{ thread: ThreadRow; inbox: InboxRow }> {
  return (await requireThreads(ctx, caller, [id]))[0]!;
}

/** Each of these threads with its inbox, in the order named; `not_found` when the caller can't see one of them. */
export async function requireThreads(ctx: Ctx, caller: Caller, ids: readonly string[]): Promise<Array<{ thread: ThreadRow; inbox: InboxRow }>> {
  const rows = await getThreads(ctx, ids);
  const theirs = new Map<string, InboxRow | undefined>();
  for (const inboxId of new Set([...rows.values()].map((row) => row.inboxId))) theirs.set(inboxId, await getInbox(ctx, inboxId));
  return ids.map((id) => {
    const thread = rows.get(id);
    const inbox = thread && theirs.get(thread.inboxId);
    if (!thread || !inbox || !mayRead(caller, inbox) || !mayOpen(caller, thread)) throw new ServiceError("not_found", "No such thread");
    return { thread, inbox };
  });
}

/** Loads every inbox's agentAccess into the cache that event filtering reads. */
export async function loadAccessCache(ctx: Ctx): Promise<void> {
  ctx.agentAccess.clear();
  const rows = await ctx.db.select({ id: inboxes.id, agentAccess: inboxes.agentAccess }).from(inboxes);
  for (const row of rows) ctx.agentAccess.set(row.id, row.agentAccess);
}

export async function refreshAccess(ctx: Ctx, inboxId: string): Promise<void> {
  const row = await ctx.db.select({ agentAccess: inboxes.agentAccess }).from(inboxes).where(eq(inboxes.id, inboxId)).get();
  if (row) ctx.agentAccess.set(inboxId, row.agentAccess);
  else ctx.agentAccess.delete(inboxId);
}
