// A rule and threads that already exist (docs/contract-rules.md): which threads are a rule's mail, sorting one again when
// mail joins it, what a person sorted by hand, and sorting the mail an inbox held before the rule was made.

import {
  isPublicMailDomain,
  isSharedPlatform,
  RULE_MATCHES_NEWEST,
  ServiceError,
  type ActionKind,
  type ApplyRuleInput,
  type ApplyRuleResult,
  type Caller,
  type RuleMatch,
  type RuleMatches,
  type RuleMatchesInput,
} from "@usualmail/core";
import { and, asc, desc, eq, inArray, isNotNull, isNull, ne, or, sql, type SQL } from "drizzle-orm";
import { actions, messages, rules, threads, type InboxRow, type RuleRow, type ThreadRow } from "../db/index.ts";
import { inList } from "../db/params.ts";
import { unique } from "../util.ts";
import { requireInbox, requirePerson, requireThreads } from "./access.ts";
import { outOfReach, performAll } from "./actions.ts";
import type { Ctx } from "./context.ts";
import { visible } from "./lists.ts";
import { normalizeListId, ruleMatches, subjectFor } from "./match.ts";
import { toRule, toThread } from "./rows.ts";
import { applyRule, checkOrder, emitRules, firstIncoming, inboxRules, requireRule } from "./rules.ts";
import { ApplyRuleSchema, check, RuleMatchesSchema } from "./schemas.ts";
import { waiting } from "./state.ts";
import { blockedSenders, getInbox, getThread, getThreads, shownIn } from "./store.ts";
import { inTurns } from "./turns.ts";

// --- Which threads are a rule's mail -----------------------------------------------------------------------

type Whose = Pick<ThreadRow, "id" | "sender">;

/** What a match reads of each message a person sees in these threads of one inbox, in which the inbox wrote nothing. */
async function mailIn(ctx: Ctx, inboxId: string, rows: readonly Whose[]) {
  const senders = new Map(rows.map((row) => [row.id, row.sender]));
  const blocked = await blockedSenders(ctx, inboxId);
  const list = await ctx.db.select({
    threadId: messages.threadId,
    outgoing: messages.outgoing,
    from: messages.from,
    to: messages.to,
    cc: messages.cc,
    subject: messages.subject,
    listId: messages.listId,
    automated: messages.automated,
  }).from(messages).where(inList(messages.threadId, [...senders.keys()]));
  return list.filter((message) => shownIn(senders.get(message.threadId) ?? null, blocked)(message));
}

/**
 * The rule a thread is the mail of: the first enabled one that fits a message, when it is the same for every incoming
 * message of the thread and the inbox wrote none of the others. Otherwise none: a rule never sorts somebody else's words
 * or an answer to the person's own mail along with what it fits.
 */
export async function ruleOf(ctx: Ctx, thread: Whose & Pick<ThreadRow, "inboxId">): Promise<RuleRow | undefined> {
  const enabled = checkOrder(await inboxRules(ctx, thread.inboxId)).filter((rule) => rule.enabled);
  if (enabled.length === 0) return undefined;
  const own = await ctx.db.select({ id: messages.id }).from(messages)
    .where(and(eq(messages.threadId, thread.id), eq(messages.outgoing, true))).limit(1).get();
  if (own) return undefined;
  const found = (await mailIn(ctx, thread.inboxId, [thread])).map((message) => {
    const subject = subjectFor(message);
    return enabled.find((rule) => ruleMatches(rule.match, subject));
  });
  return found.every((rule) => rule === found[0]) ? found[0] : undefined;
}

/** What a thread's own columns and its messages' list ids can say of a match in SQL: it may fit, or it can't. */
function mayFit({ from, domain, listId }: RuleMatch): SQL | undefined {
  return and(
    from !== undefined ? eq(threads.sender, from) : undefined,
    domain !== undefined ? sql`substr(${threads.sender}, ${-(domain.length + 1)}) IN (${`@${domain}`}, ${`.${domain}`})` : undefined,
    listId !== undefined
      ? sql`EXISTS (SELECT 1 FROM ${messages} WHERE ${messages.threadId} = ${threads.id} AND ${messages.listId} = ${normalizeListId(listId)})`
      : undefined,
  );
}

/** How many threads' messages are read at once: their recipients can be long lists. */
const READ_AT_ONCE = 500;

/** The threads of an inbox that are a match's mail, newest first. */
async function mailOf(ctx: Ctx, inboxId: string, match: RuleMatch): Promise<string[]> {
  const candidates = await ctx.db.select({ id: threads.id, sender: threads.sender }).from(threads).where(and(
    eq(threads.inboxId, inboxId),
    visible(),
    isNotNull(threads.sender),
    mayFit(match),
    sql`NOT EXISTS (SELECT 1 FROM ${messages} WHERE ${messages.threadId} = ${threads.id} AND ${messages.outgoing} = 1)`,
  )).orderBy(desc(threads.lastMessageAt), desc(threads.id));
  const found: string[] = [];
  for (let at = 0; at < candidates.length; at += READ_AT_ONCE) {
    // A turn of the event loop, as in `inTurns`: other calls are answered between two pages.
    if (at > 0) await new Promise<void>((resolve) => setTimeout(resolve, 0));
    const page = candidates.slice(at, at + READ_AT_ONCE);
    const others = new Set((await mailIn(ctx, inboxId, page))
      .filter((message) => !ruleMatches(match, subjectFor(message))).map((message) => message.threadId));
    found.push(...page.filter(({ id }) => !others.has(id)).map(({ id }) => id));
  }
  return found;
}

/** Person only: how much of the mail an inbox holds a match fits. */
export async function matchesOf(ctx: Ctx, caller: Caller, input: RuleMatchesInput): Promise<RuleMatches> {
  requirePerson(caller, "see how much mail a rule fits");
  const { inboxId, match } = check(RuleMatchesSchema, input, "Rule");
  const inbox = await requireInbox(ctx, caller, inboxId);
  const ids = await mailOf(ctx, inbox.id, match);
  const newest = ids.slice(0, RULE_MATCHES_NEWEST);
  const rows = await getThreads(ctx, newest);
  return {
    threads: ids.length,
    newest: newest.flatMap((id) => rows.get(id) ?? []).map(toThread),
    ...(match.domain !== undefined && isAnyones(ctx, match.domain) && { anyone: true }),
  };
}

/** Whether anybody can have an address at a domain: a mail provider's, or a platform's whose customers share it. */
function isAnyones(ctx: Ctx, domain: string): boolean {
  return isPublicMailDomain(ctx.avatars?.suffixes.registrableDomain(domain) ?? domain) || isSharedPlatform(domain);
}

// --- What a person sorted by hand --------------------------------------------------------------------------

const PLACES = ["done", "not_done", "stack", "unstack", "come_back", "cancel_come_back", "trash"] as const satisfies readonly ActionKind[];

/**
 * Of these threads, those a person brought back, or put somewhere other than away, and nobody placed since: the newest
 * record about where the thread is says so. One taken back counts as bringing it back when a rule, an agent or the AI
 * had done it; what a person did and took back, and a rule tried on many threads and taken back whole, never happened.
 */
async function broughtBack(ctx: Ctx, ids: readonly string[]): Promise<Set<string>> {
  const ranked = ctx.db.select({
    threadId: actions.threadId,
    kind: actions.kind,
    actorKind: actions.actorKind,
    state: actions.state,
    rank: sql<number>`row_number() over (partition by ${actions.threadId} order by ${actions.at} desc, ${actions.id} desc)`.as("rank"),
  }).from(actions).where(and(
    inList(actions.threadId, ids),
    inArray(actions.kind, [...PLACES]),
    or(
      eq(actions.state, "applied"),
      and(eq(actions.state, "undone"), ne(actions.actorKind, "person"), or(ne(actions.actorKind, "rule"), isNull(actions.batch))),
    ),
  )).as("ranked");
  const newest = await ctx.db.select().from(ranked).where(eq(ranked.rank, 1));
  return new Set(newest
    .filter(({ state, actorKind, kind }) => state === "undone" || (actorKind === "person" && kind !== "done" && kind !== "trash"))
    .map(({ threadId }) => threadId));
}

/** Whether an action of a rule's would undo what a person sorted by hand in a thread, or bring it back from done. */
type LeftAlone = (thread: ThreadRow, kind: ActionKind) => boolean;

/** Asked of the threads as they are before the rule does anything to them. */
async function leftAlone(ctx: Ctx, rows: readonly ThreadRow[]): Promise<LeftAlone> {
  const back = await broughtBack(ctx, rows.map(({ id }) => id));
  const placed = (thread: ThreadRow) => thread.stack !== null || waiting(thread, ctx.now()) || back.has(thread.id);
  // A choice without a name was made in the mailbox, which reads as the person.
  const chosen = ({ taskChoice }: ThreadRow) => taskChoice !== null && (taskChoice.by === null || taskChoice.by.kind === "person");
  return (thread, kind) => {
    switch (kind) {
      case "categorize":
        return thread.categorizedBy === "person";
      case "done":
      case "trash":
        return placed(thread);
      case "stack":
        return thread.done || placed(thread);
      case "task":
        return thread.done || chosen(thread);
      case "not_task":
        return chosen(thread);
      default:
        return false;
    }
  };
}

// --- Mail that joins a thread ------------------------------------------------------------------------------

/**
 * Mail joined a thread that is all this rule's: its actions are applied again, except where a person sorted the thread by
 * hand. Returns whether the rule counted it, for the batch's one `rule.changed`.
 */
export async function sortAgain(ctx: Ctx, inbox: InboxRow, threadId: string, rule: RuleRow): Promise<boolean> {
  const thread = await getThread(ctx, threadId);
  if (!thread || outOfReach(thread, "done")) return false;
  const left = await leftAlone(ctx, [thread]);
  const then = rule.then.filter((action) => !left(thread, action.kind));
  if (then.length === 0) return false;
  const counts = !await sortedBefore(ctx, thread, rule);
  await applyRule(ctx, inbox, thread, { ...rule, then }, counts);
  return counts;
}

/** Whether the rule sorted this thread before: it says why it is where it is, or a record names the rule. */
async function sortedBefore(ctx: Ctx, thread: ThreadRow, rule: RuleRow): Promise<boolean> {
  if (thread.reason === rule.text) return true;
  const record = await ctx.db.select({ id: actions.id }).from(actions)
    .where(and(eq(actions.threadId, thread.id), eq(actions.actorKind, "rule"), sql`json_extract(${actions.actor}, '$.ruleId') = ${rule.id}`))
    .limit(1).get();
  return record !== undefined;
}

// --- The mail already here ---------------------------------------------------------------------------------

/** Person only: a rule's actions on mail the inbox holds. Only the threads there are when it starts. */
export async function applyToMail(ctx: Ctx, caller: Caller, id: string, input: ApplyRuleInput): Promise<ApplyRuleResult> {
  requirePerson(caller, "sort mail by a rule");
  const { threadIds = [], all = false } = check(ApplyRuleSchema, input, "Rule");
  const rule = await requireRule(ctx, caller, id);
  if (!rule.enabled) throw new ServiceError("conflict", "This rule is off. Turn it on first.");
  const named = new Set<string>();
  for (const { thread } of await requireThreads(ctx, caller, unique(threadIds))) {
    if (thread.inboxId !== rule.inboxId) throw new ServiceError("invalid", `${thread.id} is in another inbox than the rule`);
    const first = await firstIncoming(ctx, thread.id);
    if (first && ruleMatches(rule.match, subjectFor(first))) named.add(thread.id);
  }
  const rest = all ? (await mailOf(ctx, rule.inboxId, rule.match)).filter((threadId) => !named.has(threadId)) : [];
  const batch = ctx.id("bat");
  const work = sortAll(ctx, rule, [...named, ...rest], named, batch);
  ctx.background(work);
  const changed = await work;
  const now = await ctx.db.select().from(rules).where(eq(rules.id, id)).get();
  return { ...(changed && { batch }), changed, rule: toRule(now ?? rule) };
}

/** Goes on if the caller is gone. `named` are sorted whatever a person did with them by hand. */
async function sortAll(ctx: Ctx, rule: RuleRow, ids: string[], named: ReadonlySet<string>, batch: string): Promise<number> {
  const actor = { kind: "rule" as const, ruleId: rule.id };
  let changed = 0;
  const settled = new Set<string>();
  await inTurns(ctx, ids, async (part) => {
    const inbox = await getInbox(ctx, rule.inboxId);
    const now = await ctx.db.select().from(rules).where(eq(rules.id, rule.id)).get();
    // Changed, switched off or deleted since, it is no longer what the person asked for.
    if (!inbox || !now?.enabled || JSON.stringify([now.match, now.then]) !== JSON.stringify([rule.match, rule.then])) return;
    const found = await getThreads(ctx, part);
    const left = await leftAlone(ctx, [...found.values()]);
    const sorted = new Set<string>();
    for (const action of rule.then) {
      const rows = await getThreads(ctx, part);
      const targets = part.flatMap((id) => rows.get(id) ?? [])
        .filter((thread) => !outOfReach(thread, action.kind) && (named.has(thread.id) || !left(found.get(thread.id)!, action.kind)));
      const records = await performAll(ctx, { action, actor, reason: now.text, taught: true, batch }, targets.map((thread) => ({ inbox, thread })), settled);
      for (const record of records) if (record) sorted.add(record.threadId);
    }
    if (sorted.size === 0) return;
    changed += sorted.size;
    await ctx.db.update(rules).set({ hits: sql`${rules.hits} + ${sorted.size}`, version: sql`${rules.version} + 1` }).where(eq(rules.id, rule.id));
  });
  if (changed) await emitRules(ctx, [rule.id]);
  return changed;
}
