// What migrations can't do in SQL alone. Runs at every start and touches only rows that still need it.
//
// - Migration 0004: the thread states records keep for undo, and rules' and teach prompts' actions, from a store of the
//   fourth revision (piles; docs/contract-sync.md, "Earlier revisions' piles"): a pile becomes its category (people
//   conversation, reads newsletter, receipts receipt; screening is screened in unknown), the triage state becomes who
//   decided the category, a `move` becomes a `categorize`, and a move into screening, which has none, leaves its rule;
//   a rule left with no action is switched off.
// - Migration 0025: IMAP mail stored before 0.2.0 gets its `fingerprint` (sync/identity.ts), worked out from what each
//   row stores, since SQL can't hash. Gmail's rows keep none: Gmail matches by ref alone.
// - Migration 0036: what the last days' mail shows of a way into an account (codes/lets-in.ts), so no agent sees a code or
//   a sign-in link that was stored before the server looked for them. The same mail is looked at for an answer owed: a
//   version before 0.4.0 that ran on this store since knew of neither.

import type { ActionInput, Category, CategorySource } from "@usualmail/core";
import { and, asc, desc, eq, gt, gte, isNull, like, ne, sql } from "drizzle-orm";
import type { BatchItem } from "drizzle-orm/batch";
import { HTML_READ, LETS_IN, letsIn, TEXT_READ, type LetsIn } from "../codes/lets-in.ts";
import { actions, inboxes, messages, rules, teachPrompts, threads } from "./index.ts";
import { inList } from "./params.ts";
import type { Ctx } from "../service/context.ts";
import type { Before, ThreadState } from "../service/state.ts";
import { runBatch } from "../service/store.ts";
import { fillFingerprints } from "../sync/identity.ts";

/** Rows given their fingerprint at once at a start. */
const FILL_CHUNK = 500;

/** How far back a start looks for ways into an account: older codes have run out, and sign-in and reset links too. */
const WAYS_IN_MS = 7 * 24 * 60 * 60_000;
/** Messages read at once for it, each cut to what is read of it. */
const WAYS_IN_CHUNK = 20;

const PILE_CATEGORY: Record<string, Category> = { people: "conversation", reads: "newsletter", receipts: "receipt", screening: "unknown" };
const TRIAGE_SOURCE: Record<string, CategorySource | null> = { by_rule: "rule", by_agent: "agent", by_person: "person", pending: null };

type LegacyState = Omit<ThreadState, "category" | "categorizedBy" | "screened" | "summary"> & { pile?: string; triage?: string };
type LegacyAction = ActionInput | { kind: "move"; pile: string };

/** A thread state from before the fifth revision, in today's shape. Nobody had decided a pending thread: it is unknown. */
export function upgradeState(state: ThreadState | LegacyState): ThreadState {
  if (!("pile" in state) || state.pile === undefined) return state as ThreadState;
  const { pile, triage, ...rest } = state as LegacyState;
  const categorizedBy = TRIAGE_SOURCE[triage ?? "pending"] ?? null;
  return {
    ...rest,
    category: categorizedBy === null ? "unknown" : PILE_CATEGORY[pile!] ?? "unknown",
    categorizedBy,
    screened: pile === "screening",
    screenedByMailbox: false,
    summary: null,
  };
}

/** A rule's or prompt's actions in today's shape: a move becomes a categorize, a move into screening goes. */
export function upgradeActions(list: LegacyAction[]): ActionInput[] {
  return list.flatMap((action): ActionInput[] => {
    if (action.kind !== "move") return [action as ActionInput];
    const category = PILE_CATEGORY[(action as { pile: string }).pile];
    return category && category !== "unknown" ? [{ kind: "categorize", category }] : [];
  });
}

/**
 * IMAP mail without a stored fingerprint (stored before migration 0025): each worked out once, a chunk at a time,
 * walking the store by id (the 0.2.0 review: asking again for rows without one re-read every row already filled), with
 * only what the fingerprint reads, and each chunk written at once.
 */
export async function fillStoredFingerprints(ctx: Ctx): Promise<void> {
  const imap = await ctx.db.select({ id: inboxes.id }).from(inboxes).where(ne(inboxes.provider, "gmail"));
  for (const inbox of imap) {
    let after = "";
    for (;;) {
      const rows = await ctx.db.select({
        id: messages.id,
        from: messages.from,
        to: messages.to,
        cc: messages.cc,
        subject: messages.subject,
        date: messages.date,
        text: messages.text,
        html: messages.html,
      }).from(messages)
        .where(and(eq(messages.inboxId, inbox.id), isNull(messages.fingerprint), gt(messages.id, after)))
        .orderBy(asc(messages.id)).limit(FILL_CHUNK);
      if (rows.length === 0) break;
      await fillFingerprints(ctx, rows);
      after = rows.at(-1)!.id;
    }
  }
}

/**
 * The last days' mail that was stored without what it shows of a way into an account: before 0.4.0, or by an older
 * version that ran on this store since. The newest first, a chunk at a time, each written at once, so a start that is cut
 * off goes on where it was. Older mail stays as it is: its category and how it skipped Screening still count.
 */
export async function lookAtStoredMail(ctx: Ctx): Promise<void> {
  for (;;) {
    const rows = await ctx.db.select({
      id: messages.id,
      threadId: messages.threadId,
      outgoing: messages.outgoing,
      automated: messages.automated,
      listId: messages.listId,
      subject: messages.subject,
      text: sql<string | null>`substr(${messages.text}, 1, ${TEXT_READ})`,
      html: sql<string | null>`substr(${messages.html}, 1, ${HTML_READ})`,
      filedBy: threads.categorizedBy,
    }).from(messages).innerJoin(threads, eq(threads.id, messages.threadId))
      .where(and(isNull(messages.letsIn), gte(messages.date, ctx.now() - WAYS_IN_MS)))
      .orderBy(desc(messages.date)).limit(WAYS_IN_CHUNK);
    if (rows.length === 0) return;
    const statements: BatchItem<"sqlite">[] = [];
    const most = new Map<string, LetsIn>();
    for (const row of rows) {
      const shown = letsIn(row);
      // An agent of an older version filed mail without anybody having looked at it for this, so its word settles nothing.
      const found = shown === LETS_IN.may && row.filedBy === "agent" ? LETS_IN.says : shown;
      statements.push(ctx.db.update(messages).set({ letsIn: found }).where(eq(messages.id, row.id)));
      if (found > (most.get(row.threadId) ?? 0)) most.set(row.threadId, found);
    }
    for (const [id, found] of most) {
      statements.push(ctx.db.update(threads).set({ letsIn: found, version: sql`${threads.version} + 1` })
        .where(and(eq(threads.id, id), sql`${threads.letsIn} < ${found}`)));
    }
    // Whether somebody waits for an answer in them: the engine looks once it runs (answers/settle.ts).
    statements.push(ctx.db.update(threads).set({ answerLookAt: ctx.now() }).where(inList(threads.id, [...new Set(rows.map((row) => row.threadId))])));
    await runBatch(ctx, statements);
  }
}

export async function upgradeStore(ctx: Ctx): Promise<void> {
  await fillStoredFingerprints(ctx);
  await lookAtStoredMail(ctx);
  const old = await ctx.db.select({ id: actions.id, before: actions.before }).from(actions).where(like(sql`${actions.before}`, '%"pile"%'));
  for (const row of old) {
    const before: Before = {
      ...row.before,
      threads: row.before.threads.map((entry) => ({
        ...entry,
        state: upgradeState(entry.state),
        ...(entry.after && { after: upgradeState(entry.after) }),
      })),
    };
    await ctx.db.update(actions).set({ before }).where(eq(actions.id, row.id));
  }
  const oldRules = await ctx.db.select().from(rules).where(like(sql`${rules.then}`, '%"move"%'));
  for (const rule of oldRules) {
    const then = upgradeActions(rule.then as LegacyAction[]);
    await ctx.db.update(rules).set({
      then,
      ...(then.length === 0 && { enabled: false }),
      version: rule.version + 1,
    }).where(eq(rules.id, rule.id));
  }
  const prompts = await ctx.db.select().from(teachPrompts).where(like(sql`${teachPrompts.rule}`, '%"move"%'));
  for (const prompt of prompts) {
    const then = upgradeActions(prompt.rule.then as LegacyAction[]);
    if (then.length === 0) await ctx.db.delete(teachPrompts).where(eq(teachPrompts.id, prompt.id));
    else await ctx.db.update(teachPrompts).set({ rule: { ...prompt.rule, then } }).where(eq(teachPrompts.id, prompt.id));
  }
}
