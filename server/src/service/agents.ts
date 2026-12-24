// Whom a token stands for, and what an agent may do in each inbox, as a person set it (docs/contract-agents.md, "What it
// may do in each inbox"): changing it, and who an agent is at this moment.

import { ServiceError, type AgentLevels, type Caller, type Device, type DevicePatch } from "@usualmail/core";
import { and, eq, isNull, ne, sql } from "drizzle-orm";
import type { BatchItem } from "drizzle-orm/batch";
import { devices, inboxes, type DeviceRow } from "../db/index.ts";
import { inList } from "../db/params.ts";
import { refreshAccess, requirePerson } from "./access.ts";
import type { Ctx } from "./context.ts";
import { levelsOf, toDevice, toInbox } from "./rows.ts";
import { check, DevicePatchSchema } from "./schemas.ts";
import { runBatch } from "./store.ts";

/** The caller a device's token stands for. */
export function callerOf(row: DeviceRow): Caller {
  return row.kind === "person"
    ? { actor: { kind: "person", deviceId: row.id } }
    : { actor: { kind: "agent", agentId: row.id, name: row.name }, inboxIds: row.inboxIds ?? [], levels: levelsOf(row) };
}

/** Notes that a device is in use, at most once a minute, to keep writes down. */
export async function noteSeen(ctx: Ctx, row: DeviceRow): Promise<void> {
  if (row.lastSeenAt !== null && ctx.now() - row.lastSeenAt <= 60_000) return;
  await ctx.db.update(devices).set({ lastSeenAt: ctx.now() }).where(eq(devices.id, row.id));
}

/** An agent as it is now, or null once it is removed: its levels may have changed since it called. */
export async function agentNow(ctx: Ctx, id: string): Promise<Caller | null> {
  const row = await ctx.db.select().from(devices).where(and(eq(devices.id, id), eq(devices.kind, "agent"), isNull(devices.revokedAt))).get();
  return row ? callerOf(row) : null;
}

/** An agent's inboxes and levels without one of them. */
export function withoutInbox(row: Pick<DeviceRow, "inboxIds" | "levels">, inboxId: string): Pick<DeviceRow, "inboxIds" | "levels"> {
  return {
    inboxIds: (row.inboxIds ?? []).filter((id) => id !== inboxId),
    levels: row.levels && Object.fromEntries(Object.entries(row.levels).filter(([id]) => id !== inboxId)),
  };
}

/** `invalid` unless each of these is an inbox here. */
export async function assertInboxes(ctx: Ctx, ids: readonly string[]): Promise<void> {
  const known = new Set((await ctx.db.select({ id: inboxes.id }).from(inboxes)).map((row) => row.id));
  const unknown = ids.filter((id) => !known.has(id));
  if (unknown.length) throw new ServiceError("invalid", `No such inbox: ${unknown.join(", ")}`);
}

/** What letting an agent see inboxes needs: the statements for the caller's batch, and what to do once they are written. */
export interface Opening {
  statements: BatchItem<"sqlite">[];
  announce(): Promise<void>;
}

/**
 * Turns `agentAccess` on for those of these inboxes that have it off, since a person just chose them for the agent
 * `agentId`. Every other agent that had been given such an inbox loses it, so nobody else gets in with this one.
 */
export async function openInboxes(ctx: Ctx, ids: readonly string[], agentId: string): Promise<Opening> {
  const closed = ids.length === 0 ? [] : await ctx.db.select({ id: inboxes.id }).from(inboxes)
    .where(and(inList(inboxes.id, ids), eq(inboxes.agentAccess, false)));
  if (closed.length === 0) return { statements: [], announce: async () => {} };
  const others = await ctx.db.select().from(devices).where(and(eq(devices.kind, "agent"), ne(devices.id, agentId), isNull(devices.revokedAt)));
  const statements: BatchItem<"sqlite">[] = closed.map(({ id }) =>
    ctx.db.update(inboxes).set({ agentAccess: true, version: sql`${inboxes.version} + 1` }).where(eq(inboxes.id, id)));
  for (const other of others) {
    const left = closed.reduce<Pick<DeviceRow, "inboxIds" | "levels">>((row, { id }) => withoutInbox(row, id), other);
    if (left.inboxIds!.length === (other.inboxIds ?? []).length) continue;
    statements.push(ctx.db.update(devices).set(left).where(eq(devices.id, other.id)));
  }
  return {
    statements,
    async announce() {
      for (const { id } of closed) {
        await refreshAccess(ctx, id);
        const row = await ctx.db.select().from(inboxes).where(eq(inboxes.id, id)).get();
        if (row) ctx.emit({ type: "inbox.changed", inbox: toInbox(row) });
      }
    },
  };
}

/** Person only: an agent's levels, whole, from its next request on. */
export async function updateDevice(ctx: Ctx, caller: Caller, id: string, input: DevicePatch): Promise<Device> {
  requirePerson(caller, "change what an agent may do");
  const levels: AgentLevels = check(DevicePatchSchema, input, "Change").levels;
  return ctx.lock.run(async () => {
    const row = await ctx.db.select().from(devices).where(and(eq(devices.id, id), isNull(devices.revokedAt))).get();
    if (!row) throw new ServiceError("not_found", "No such device");
    if (row.kind !== "agent") throw new ServiceError("invalid", "Only an agent has levels: a person's device may do everything");
    const inboxIds = Object.keys(levels);
    await assertInboxes(ctx, inboxIds);
    const opening = await openInboxes(ctx, inboxIds, id);
    await runBatch(ctx, [ctx.db.update(devices).set({ inboxIds, levels }).where(eq(devices.id, id)), ...opening.statements]);
    await opening.announce();
    return toDevice({ ...row, inboxIds, levels });
  });
}
