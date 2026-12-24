// A search asked in a sentence (docs/contract-search.md, "Asking in a sentence"): the summarize job's model turns it
// into the filters and text a search takes. Person only. One request, never sent twice, given up on after a few
// seconds; only the sentence and today's date leave the server (`ask-words.ts`). The answer searches nothing and
// returns no mail. Whatever the AI does, what comes back is a search that can be run: the sentence as if it had been
// typed, when the AI isn't set up, is paused, is waiting after a failure, fails now, or gives nothing usable.

import { ServiceError, type AiState, type Caller, type SearchAskInput, type SearchAskResult, type SearchUnderstood } from "@usualmail/core";
import { askLimit, askOnce } from "../ai/ask-once.ts";
import { AiServiceError } from "../ai/models.ts";
import { boundaryId, sentDay } from "../ai/prompt.ts";
import { effectiveModels, loadState, mayRun, openCredentials } from "../ai/state.ts";
import { currentStatus, recordAnswer, recordFailure } from "../ai/status.ts";
import { recordUsage } from "../ai/usage.ts";
import { requirePerson } from "../service/access.ts";
import type { Ctx } from "../service/context.ts";
import { check, SearchAskSchema } from "../service/schemas.ts";
import { askRequest, checkAsk, oneLine } from "./ask-words.ts";
import { prepare, zoneOf } from "./local.ts";

/** How many sentences one device may ask in a minute: each is a request to the person's AI account. */
export const ASK_PER_MINUTE = 10;
/** How long the server waits for the model before it answers with the sentence as typed. */
export const ASK_TIMEOUT_MS = 15_000;

const limitRate = askLimit(ASK_PER_MINUTE, "Too many sentences asked in a minute; try again shortly, or search by typing");

export async function askSearch(ctx: Ctx, caller: Caller, input: SearchAskInput): Promise<SearchAskResult> {
  requirePerson(caller, "ask search in a sentence");
  const given = check(SearchAskSchema, input, "Ask");
  const question = oneLine(given.question);
  if (!question) throw new ServiceError("invalid", "Ask needs a sentence");
  const scope = { ...(given.inboxIds && { inboxIds: given.inboxIds }), ...(given.tz !== undefined && { tz: given.tz }) };
  // The sentence as if it had been typed: what stands when the AI can't help. It also checks the inboxes and the zone.
  const typed = (await prepare(ctx, caller, { q: question, ...scope })).parsed.understood;
  const zone = zoneOf(given.tz, ctx.host.timeZone);
  const asTyped = (ai: AiState, detail?: string): SearchAskResult => result(typed, false, ai, detail);

  const row = await loadState(ctx);
  if (!mayRun(row, ctx.now()).ok) {
    // Not set up, paused, or waiting after a failure: nothing is sent.
    const status = await currentStatus(ctx);
    return asTyped(status.state === "working" ? "unavailable" : status.state, status.detail);
  }
  const credentials = await openCredentials(ctx, row);
  const model = effectiveModels(ctx, row)?.summarize;
  if (!credentials || !model) return asTyped("not_set_up", "Set an AI key to have mail categorized and summarized.");
  limitRate(ctx, caller);

  const request = askRequest(model, question, boundaryId(ctx.host.random.bytes(9)), sentDay(ctx.now(), zone));
  let answer: Awaited<ReturnType<typeof askOnce>>;
  try {
    answer = await askOnce(ctx, ctx.models.open(credentials), request, ASK_TIMEOUT_MS);
  } catch (error) {
    await recordUsage(ctx, "ask", model, { failed: true });
    // Only a service error's own words are kept, as for mail: never the error, which may hold what was sent.
    const known = error instanceof AiServiceError ? error : new AiServiceError("unavailable", "The AI request failed in an unexpected way.");
    await ctx.lock.run(() => recordFailure(ctx, known, "summarize"));
    return asTyped(known.failure, (await currentStatus(ctx)).detail);
  }
  if (answer === "too_long") {
    await recordUsage(ctx, "ask", model, { failed: true });
    return asTyped("unavailable", "The AI took too long to answer, so the sentence is searched as typed.");
  }
  await recordUsage(ctx, "ask", model, { usage: answer.usage, generation: answer.generation ?? null });
  await ctx.lock.run(() => recordAnswer(ctx, false));

  const checked = checkAsk(answer.value, question, zone, ctx.now());
  // By field and reason only: never what the person or the model wrote.
  if (checked.dropped.length) ctx.host.log.info(`AI search ask dropped ${checked.dropped.join(", ")}`);
  if (!checked.usable || Object.keys(checked.query).length === 0) return asTyped("working");
  let understood: SearchUnderstood;
  try {
    // The same parser and limits a typed search goes through.
    understood = (await prepare(ctx, caller, { ...checked.query, ...scope })).parsed.understood;
  } catch (error) {
    if (error instanceof ServiceError && error.code === "invalid") return asTyped("working");
    throw error;
  }
  const { text: _text, inboxIds: _inboxIds, ...filters } = understood;
  return result(understood, Object.keys(filters).length > 0, "working");
}

/** `text` is what stands in the search field: the free text, then each word to leave out with its minus. */
function result(understood: SearchUnderstood, found: boolean, ai: AiState, detail?: string): SearchAskResult {
  const left = (understood.exclude ?? []).map((word) => (/\s/.test(word) ? `-"${word}"` : `-${word}`));
  return { understood, text: [understood.text, ...left].filter(Boolean).join(" "), found, ai, ...(detail && { detail }) };
}
