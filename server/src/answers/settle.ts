// Working out who owes an answer (docs/contract-answers.md, "When the server looks"): mail that joins or leaves a thread
// starts its wait anew (`answerMailChanged`); the sync engine's timer looks at the threads whose time has come
// (`settleAnswers`); the AI's answer comes back through `answerJudged`. Callers hold `ctx.lock`.

import { and, asc, desc, eq, isNotNull, lte, sql } from "drizzle-orm";
import { serverTimeZone } from "../ai/payment-dates.ts";
import { loadState } from "../ai/state.ts";
import { messages, threads, type AnswerFacts, type MessageRow, type ThreadRow } from "../db/index.ts";
import type { Ctx } from "../service/context.ts";
import { blockedSenders, emitThread, getThread, shownIn } from "../service/store.ts";
import { answerDueAt, answerGoneAt } from "./due.ts";
import { mayBeListed, ownAddresses, whoOwes, type OwnAddresses } from "./owed.ts";
import { servedAnswer } from "./served.ts";
import { asksSomething, ownWords } from "./words.ts";

/** How long the AI has to say whether a mail asked something before the server's own reading decides. */
export const AI_ANSWERS_WITHIN_MS = 60 * 60_000;
/** Threads looked at in one go; the timer comes back at once for the rest. */
const AT_ONCE = 50;

/**
 * What is known of the newest message a person sees in the thread, as it stands: what was known while it is the same one,
 * else still to be asked.
 */
async function factsNow(ctx: Ctx, row: ThreadRow, own: OwnAddresses): Promise<AnswerFacts | null> {
  const blocked = await blockedSenders(ctx, row.inboxId);
  const newest = (await ctx.db.select({
    id: messages.id, date: messages.date, inboxId: messages.inboxId, outgoing: messages.outgoing, from: messages.from, to: messages.to,
    cc: messages.cc, automated: messages.automated, listId: messages.listId,
  }).from(messages).where(eq(messages.threadId, row.id)).orderBy(desc(messages.date), desc(messages.id))).find(shownIn(row.sender, blocked));
  if (!newest) return null;
  // A date still to come (a clock that is off) counts from now.
  const known = row.answer?.messageId === newest.id ? row.answer : null;
  const at = known?.at ?? Math.min(newest.date, ctx.now());
  if (answerGoneAt(at) <= ctx.now()) return null;
  const owedBy = whoOwes(newest, own, blocked);
  if (!owedBy) return null;
  return known?.owedBy === owedBy ? known : { messageId: newest.id, owedBy, at, asked: null };
}

type Settled = Pick<ThreadRow, "answer" | "answerLookAt" | "answerAsk">;

/** Writes what came of a look; the version rises, and `true` is answered, when who owes an answer changed as served. */
async function save(ctx: Ctx, row: ThreadRow, next: Settled): Promise<boolean> {
  const answerOwedBy = servedAnswer(next.answer, row.noAnswerFor);
  const shown = answerOwedBy !== row.answerOwedBy;
  const same = !shown && next.answerLookAt === row.answerLookAt && next.answerAsk === row.answerAsk
    && JSON.stringify(next.answer) === JSON.stringify(row.answer);
  if (!same) {
    await ctx.db.update(threads).set({ ...next, answerOwedBy, ...(shown && { version: sql`${threads.version} + 1` }) }).where(eq(threads.id, row.id));
  }
  return shown;
}

const NOTHING: Settled = { answer: null, answerLookAt: null, answerAsk: false };

function dueAt(ctx: Ctx, facts: AnswerFacts): number {
  return answerDueAt(facts.owedBy, facts.at, serverTimeZone(ctx.host.timeZone));
}

/**
 * Mail joined the thread or left it: the newest message a person sees may be another one, whose wait starts now. Nothing
 * is judged here. Sends no event (the sync does, by the version). Returns whether there is a new time to look at.
 */
export async function answerMailChanged(ctx: Ctx, threadId: string, own: () => Promise<OwnAddresses>): Promise<boolean> {
  const row = await getThread(ctx, threadId);
  if (!row || row.removed) return false;
  const facts = await factsNow(ctx, row, await own());
  if (JSON.stringify(facts) === JSON.stringify(row.answer)) return false;
  const answerLookAt = facts && dueAt(ctx, facts);
  await save(ctx, row, { answer: facts, answerLookAt, answerAsk: false });
  return answerLookAt !== null;
}

/** When the next thread is to be looked at, if any. */
export async function nextAnswerLook(ctx: Ctx): Promise<number | null> {
  const row = await ctx.db.select({ at: threads.answerLookAt }).from(threads).where(isNotNull(threads.answerLookAt)).orderBy(asc(threads.answerLookAt)).limit(1).get();
  return row?.at ?? null;
}

/**
 * An older version that ran on this store since knows nothing of answers: a thread mail joined meanwhile is looked at again.
 */
export async function answersAtStart(ctx: Ctx): Promise<void> {
  await ctx.db.update(threads).set({ answerLookAt: ctx.now() })
    .where(and(isNotNull(threads.answerLookAt), sql`json_extract(${threads.answer}, '$.at') < ${threads.lastMessageAt}`));
}

/**
 * Looks at the threads whose time has come: some are listed, some leave, some wait for the AI's answer, which is asked for
 * at once.
 */
export async function settleAnswers(ctx: Ctx): Promise<void> {
  const due = await ctx.db.select().from(threads).where(and(isNotNull(threads.answerLookAt), lte(threads.answerLookAt, ctx.now())))
    .orderBy(asc(threads.answerLookAt), asc(threads.id)).limit(AT_ONCE);
  if (due.length === 0) return;
  const own = await ownAddresses(ctx)();
  let ask = false;
  for (const row of due) {
    const next = await look(ctx, row, own);
    ask ||= next.answerAsk;
    if (await save(ctx, row, next)) emitThread(ctx, (await getThread(ctx, row.id))!);
  }
  if (ask) ctx.aiQueue.wake();
}

/** What one look comes to. Its next time is always ahead, or none, so nothing is looked at twice in a row. */
async function look(ctx: Ctx, row: ThreadRow, own: OwnAddresses): Promise<Settled> {
  const facts = row.removed ? null : await factsNow(ctx, row, own);
  if (!facts) return NOTHING;
  const due = dueAt(ctx, facts);
  if (due > ctx.now()) return { answer: facts, answerLookAt: due, answerAsk: false };
  if (facts.asked !== null) return judged(facts);
  // Not where the lists would hold it, or "No reply needed" was said already: looked at again when that changes.
  if (!mayBeListed(row, facts.owedBy) || row.noAnswerFor === facts.messageId) return { answer: facts, answerLookAt: null, answerAsk: false };
  const message = (await ctx.db.select().from(messages).where(eq(messages.id, facts.messageId)).get())!;
  const words = ownWords(message.text, message.html);
  // Asked an hour ago, and the AI hasn't answered: the server's own reading decides, as it does for what no AI may read.
  if (words && !row.answerAsk && !row.done && await aiIsOn(ctx)) {
    return { answer: facts, answerLookAt: ctx.now() + AI_ANSWERS_WITHIN_MS, answerAsk: true };
  }
  return judged({ ...facts, asked: asksSomething(words) });
}

/** Listed until it is too old, or never looked at again until newer mail joins it. */
function judged(facts: AnswerFacts): Settled {
  return { answer: facts, answerLookAt: facts.asked ? answerGoneAt(facts.at) : null, answerAsk: false };
}

/** A key is set and the AI isn't paused. A failure's short wait is worth waiting out. */
async function aiIsOn(ctx: Ctx): Promise<boolean> {
  const state = await loadState(ctx);
  return state.aiCredentials !== null && !state.aiPaused;
}

/** What the AI is to be asked about: the thread and the message, while both are still what was asked about. */
export interface AskedAbout {
  thread: ThreadRow;
  message: MessageRow;
  /** Its own words. */
  words: string;
}

/**
 * The thread's message to ask the AI about, or null when there is nothing to ask any more (done meanwhile, "No reply
 * needed" said of it): then it is no longer marked to be asked about.
 */
export async function answerToAsk(ctx: Ctx, threadId: string): Promise<AskedAbout | null> {
  const thread = await getThread(ctx, threadId);
  if (!thread?.answerAsk) return null;
  const { answer } = thread;
  const message = answer && await ctx.db.select().from(messages).where(eq(messages.id, answer.messageId)).get();
  if (message && !thread.done && thread.noAnswerFor !== message.id && mayBeListed(thread, answer.owedBy)) {
    const words = ownWords(message.text, message.html);
    if (words) return { thread, message, words };
  }
  // Looked at again at once: it settles without the AI, or waits until the thread is back where the lists hold it.
  await ctx.db.update(threads).set({ answerAsk: false, answerLookAt: answer ? ctx.now() : null }).where(eq(threads.id, threadId));
  if (answer) ctx.hooks.timersChanged();
  return null;
}

/** The AI's answer for this message; null when it can't be used, and the server's own reading decides. */
export async function answerJudged(ctx: Ctx, about: AskedAbout, asked: boolean | null): Promise<void> {
  const row = await getThread(ctx, about.thread.id);
  // Newer mail joined meanwhile: the answer was for the one before it.
  if (!row?.answerAsk || row.answer?.messageId !== about.message.id) return;
  const next = judged({ ...row.answer, asked: asked ?? asksSomething(about.words) });
  if (await save(ctx, row, next)) emitThread(ctx, (await getThread(ctx, row.id))!);
  ctx.hooks.timersChanged();
}
