// What each agent read and did (docs/contract-agents.md, "What it read and did"), so a person can look it up. Written
// before the agent gets its answer: nothing is handed out that isn't noted. The same thing done again in the same hour is
// one entry, so an agent that looks every minute fills no page. Kept 90 days, also after the agent is removed.

import {
  AGENT_LOG_DAYS,
  AGENT_LOG_WORDS_MAX,
  ServiceError,
  type ActionInput,
  type ActResult,
  type AgentLogDeed,
  type AgentLogEntry,
  type AgentLogKind,
  type AgentLogList,
  type AgentLogQuery,
  type Brief,
  type Caller,
  type ListQuery,
  type Page,
  type SearchQuery,
  type SearchResult,
  type UndoBatchResult,
} from "@usualmail/core";
import { and, desc, eq, gte, inArray, lt, sql } from "drizzle-orm";
import { actions, agentLog, devices, threads } from "../db/index.ts";
import { decodeCursor, encodeCursor, iso, pageLimit, unique } from "../util.ts";
import { requirePerson } from "./access.ts";
import type { Ctx } from "./context.ts";
import { AgentLogQuerySchema, check } from "./schemas.ts";

const HOUR_MS = 60 * 60_000;
/** The newest entries kept of each agent, whatever their age. */
export const KEPT_OF_EACH = 10_000;
/** The kinds whose words come from the mail: a file's name, a draft's subject. The others' name an action or a list. */
const FROM_MAIL: AgentLogKind[] = ["file", "drafted", "undrafted"];

/** What an agent did, as it is noted. */
export interface Deed {
  kind: AgentLogKind;
  inboxId?: string | null | undefined;
  threadId?: string | null | undefined;
  words?: string | null | undefined;
  /** How many mails (default 1). */
  count?: number;
  /**
   * A list or a search asked for from its start: it hands out the same mails again, so of several looks in an hour the
   * longest counts. A further page, as anything else, adds to them.
   */
  fresh?: boolean;
}

/** Notes what an agent did. Nothing for anybody else. */
export async function note(ctx: Ctx, caller: Caller, deed: Deed): Promise<void> {
  if (caller.actor.kind !== "agent") return;
  const agentId = caller.actor.agentId;
  const at = ctx.now();
  const count = deed.count ?? 1;
  const inboxId = deed.inboxId ?? null;
  const threadId = deed.threadId ?? null;
  const words = deed.words ? cut(deed.words) : null;
  const same = ctx.db.select({ id: agentLog.id }).from(agentLog).where(and(
    eq(agentLog.agentId, agentId),
    gte(agentLog.at, Math.floor(at / HOUR_MS) * HOUR_MS),
    eq(agentLog.kind, deed.kind),
    sql`${agentLog.inboxId} IS ${inboxId}`,
    sql`${agentLog.threadId} IS ${threadId}`,
    sql`${agentLog.words} IS ${words}`,
  )).orderBy(desc(agentLog.at)).limit(1);
  const [merged] = await ctx.db.update(agentLog)
    .set({ at, count: deed.fresh ? sql`max(${agentLog.count}, ${count})` : sql`${agentLog.count} + ${count}` })
    .where(sql`${agentLog.id} = ${same}`).returning({ id: agentLog.id });
  if (merged) return;
  // The thread's mail may have gone while the agent was given its file: an entry then keeps no words of it either.
  const kept = threadId && words && FROM_MAIL.includes(deed.kind)
    ? sql<string | null>`(SELECT ${words} WHERE NOT EXISTS (SELECT 1 FROM ${threads} WHERE ${threads.id} = ${threadId} AND ${threads.removed}))`
    : words;
  await ctx.db.insert(agentLog).values({ id: ctx.id("log"), agentId, at, kind: deed.kind, inboxId, threadId, words: kept, count });
  if (at - ctx.agentLogPrunedAt > HOUR_MS) await pruneAgentLog(ctx);
}

/** One line of plain text, at most as long as an entry's words may be. */
function cut(text: string): string {
  const line = text.replace(/[\s\p{Cc}]+/gu, " ").trim();
  return line.length <= AGENT_LOG_WORDS_MAX ? line : `${line.slice(0, AGENT_LOG_WORDS_MAX - 1).replace(/[\ud800-\udbff]$/, "").trimEnd()}…`;
}

/** What clears the words entries took from a thread's mail, for the batch that forgets it (src/sync/forget.ts). */
export function logWordsClearing(ctx: Ctx, threadId: string) {
  return ctx.db.update(agentLog).set({ words: null }).where(and(eq(agentLog.threadId, threadId), inArray(agentLog.kind, FROM_MAIL)));
}

/** Drops entries that are too old, and an agent's oldest beyond its newest `KEPT_OF_EACH`. */
export async function pruneAgentLog(ctx: Ctx): Promise<void> {
  ctx.agentLogPrunedAt = ctx.now();
  await ctx.db.delete(agentLog).where(lt(agentLog.at, ctx.now() - AGENT_LOG_DAYS * 24 * HOUR_MS));
  await ctx.db.delete(agentLog).where(sql`${agentLog.id} IN (SELECT id FROM (
    SELECT id, row_number() OVER (PARTITION BY agent_id ORDER BY at DESC, id DESC) AS place FROM agent_log) WHERE place > ${KEPT_OF_EACH})`);
}

// --- What the service's methods note, each with its answer -------------------------------------------------

/** A page of a list, once it is noted that an agent got it. */
export async function listed<P extends Page<unknown>>(ctx: Ctx, caller: Caller, list: AgentLogList, query: ListQuery, page: Promise<P>): Promise<P> {
  const got = await page;
  await note(ctx, caller, { kind: "listed", words: list, inboxId: query.inboxId, count: got.items.length, fresh: query.cursor === undefined });
  return got;
}

export async function searched(ctx: Ctx, caller: Caller, query: SearchQuery, result: Promise<SearchResult>): Promise<SearchResult> {
  const got = await result;
  const only = query.inboxIds && unique(query.inboxIds).length === 1 ? query.inboxIds[0] : undefined;
  await note(ctx, caller, { kind: "searched", words: searchWords(query), inboxId: only, count: got.items.length, fresh: query.cursor === undefined });
  return got;
}

/** What was searched for in words a person can read and type again: the text, then the filters as operators. */
export function searchWords(query: SearchQuery): string {
  const about = (name: string, value: string | undefined) => (value ? [`${name}:${/\s/.test(value) ? `"${value}"` : value}`] : []);
  return [
    ...(query.q?.trim() ? [query.q] : []),
    ...(query.kinds ?? []).map((kind) => `kind:${kind}`),
    ...about("from", query.from),
    ...about("to", query.to),
    ...about("subject", query.subject),
    ...(query.hasAttachment === undefined ? [] : [query.hasAttachment ? "has:attachment" : "-has:attachment"]),
    ...about("after", query.after?.slice(0, 10)),
    ...about("before", query.before?.slice(0, 10)),
    ...(query.unread === undefined ? [] : [query.unread ? "is:unread" : "is:read"]),
  ].join(" ");
}

export async function readBrief<B extends Brief | null>(ctx: Ctx, caller: Caller, brief: Promise<B>): Promise<B> {
  const got = await brief;
  const count = got?.sections.reduce((sum, section) => sum + section.highlights.length, 0);
  if (got) await note(ctx, caller, { kind: "listed", words: "brief" satisfies AgentLogList, count, fresh: true });
  return got;
}

/** An action as an entry names it: its kind, with the category or the stack it was about. */
export function deedOf(action: ActionInput): AgentLogDeed {
  if (action?.kind === "categorize") return `categorize:${action.category}`;
  return action?.kind === "stack" ? `stack:${action.stack}` : action?.kind;
}

/**
 * An action or decisions: one entry for each inbox, and another for what waits for a person's yes there, with how many of
 * its mails, and the mail when it was one.
 */
export async function acted(ctx: Ctx, caller: Caller, what: AgentLogDeed, result: Promise<ActResult>, about: "records" | "threads" = "records"): Promise<ActResult> {
  const got = await result;
  const waiting = new Set(got.records.filter((record) => record.state === "proposed").map((record) => record.threadId));
  const mails = about === "records" ? got.records : got.threads.map((thread) => ({ threadId: thread.id, inboxId: thread.inboxId }));
  for (const inboxId of new Set(mails.map((mail) => mail.inboxId))) {
    const ids = unique(mails.filter((mail) => mail.inboxId === inboxId).map((mail) => mail.threadId));
    for (const [kind, named] of [["acted", ids.filter((id) => !waiting.has(id))], ["proposed", ids.filter((id) => waiting.has(id))]] as const) {
      if (named.length) await note(ctx, caller, { kind, words: what, inboxId, threadId: named.length === 1 ? named[0] : null, count: named.length });
    }
  }
  return got;
}

/** A whole batch of actions taken back, in its inbox when it was in one. */
export async function undidBatch(ctx: Ctx, caller: Caller, batch: string, result: Promise<UndoBatchResult>): Promise<UndoBatchResult> {
  const got = await result;
  if (caller.actor.kind !== "agent" || got.undone === 0) return got;
  const [first, another] = await ctx.db.selectDistinct({ inboxId: actions.inboxId }).from(actions).where(eq(actions.batch, batch)).limit(2);
  await note(ctx, caller, { kind: "undid", inboxId: another ? null : first?.inboxId, count: got.undone });
  return got;
}

// --- What a person reads -----------------------------------------------------------------------------------

/** An agent's entries, newest first, equal times by id, descending. Also of an agent that was removed. */
export async function readAgentLog(ctx: Ctx, caller: Caller, id: string, input: AgentLogQuery): Promise<Page<AgentLogEntry>> {
  requirePerson(caller, "see what an agent read and did");
  const query = check(AgentLogQuerySchema, input, "Query");
  const agent = await ctx.db.select({ kind: devices.kind }).from(devices).where(eq(devices.id, id)).get();
  if (agent?.kind !== "agent") throw new ServiceError("not_found", "No such agent");
  const limit = pageLimit(query.limit);
  const after = query.cursor ? decodeCursor(query.cursor) : undefined;
  const rows = await ctx.db.select({ entry: agentLog, subject: threads.subject }).from(agentLog)
    .leftJoin(threads, and(eq(threads.id, agentLog.threadId), eq(threads.removed, false)))
    .where(and(
      eq(agentLog.agentId, id),
      after && sql`(${agentLog.at} < ${after.at} OR (${agentLog.at} = ${after.at} AND ${agentLog.id} < ${String(after.tie)}))`,
    )).orderBy(desc(agentLog.at), desc(agentLog.id)).limit(limit + 1);
  const page = rows.slice(0, limit);
  const last = page.at(-1)?.entry;
  return {
    items: page.map(({ entry, subject }) => ({
      id: entry.id,
      at: iso(entry.at),
      kind: entry.kind,
      ...(entry.inboxId && { inboxId: entry.inboxId }),
      ...(entry.threadId && { threadId: entry.threadId }),
      ...(subject !== null && { subject }),
      ...(entry.words && { words: entry.words }),
      count: entry.count,
    })),
    ...(rows.length > limit && last && { nextCursor: encodeCursor({ at: last.at, tie: last.id }) }),
  };
}
