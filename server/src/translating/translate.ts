// A message in the person's language, when they ask for it (docs/contract-translating.md). The summarize job's model
// translates its words, a long message in several requests at once, never sent twice and given up on after a while; the
// server puts them back where they stood (pieces.ts). Nothing is saved or recorded: the message goes to the person who
// asked. What goes wrong is answered to them and never touches the AI's state, so sorting goes on whatever happens here.

import { ServiceError, SUBJECT_LIMIT, TRANSLATE_DEFAULT_LANGUAGE, type AiState, type Caller, type Id, type TranslateInput, type Translation } from "@usualmail/core";
import { eq } from "drizzle-orm";
import { askLimit, askOnce } from "../ai/ask-once.ts";
import { AiServiceError, scrubKey } from "../ai/models.ts";
import { sendableMessages, subjectToSend } from "../ai/process.ts";
import { boundaryId } from "../ai/prompt.ts";
import { effectiveModels, loadState, openCredentials } from "../ai/state.ts";
import { recordUsage } from "../ai/usage.ts";
import { messages } from "../db/index.ts";
import { requirePerson, requireThread } from "../service/access.ts";
import type { Ctx } from "../service/context.ts";
import { check, TranslateSchema } from "../service/schemas.ts";
import { messagesOf } from "../service/views.ts";
import { languageOf } from "./languages.ts";
import { acceptPiece, htmlPieces, textPieces, type MailPieces, type SentLine } from "./pieces.ts";
import { translationRequest } from "./prompt.ts";

/** How many messages one device may have translated in a minute. */
export const TRANSLATIONS_PER_MINUTE = 20;
/** How long the server waits for the model. An app waits a minute for any answer. */
export const TRANSLATE_TIMEOUT_MS = 45_000;

const limitRate = askLimit(TRANSLATIONS_PER_MINUTE, "Too many translations asked for in a minute; try again shortly");

export async function translate(ctx: Ctx, caller: Caller, messageId: Id, input: TranslateInput = {}): Promise<Translation> {
  requirePerson(caller, "ask for a translation");
  const { language: tag = TRANSLATE_DEFAULT_LANGUAGE } = check(TranslateSchema, input, "Ask");
  const language = languageOf(tag);
  if (!language) throw new ServiceError("invalid", "language must be a language tag, such as \"en\" or \"pt-BR\"");
  const noSuch = () => new ServiceError("not_found", "No such message, or its sender is blocked");
  const row = await ctx.db.select({ threadId: messages.threadId }).from(messages).where(eq(messages.id, messageId)).get();
  if (!row) throw noSuch();
  const { thread } = await requireThread(ctx, caller, row.threadId).catch(() => {
    throw noSuch();
  });
  if (thread.trashed || thread.removed) throw new ServiceError("conflict", "This mail is in the trash, so nothing of it goes to the AI");
  if (thread.category === "otp") throw new ServiceError("conflict", "A one-time code isn't sent to be translated");
  const sendable = await sendableMessages(ctx, thread);
  const message = sendable.some(({ id }) => id === messageId) ? (await messagesOf(ctx, [thread])).find(({ id }) => id === messageId) : undefined;
  if (!message) throw noSuch();

  const state = await loadState(ctx);
  const nothing = (ai: AiState, detail: string): Translation => ({ messageId, language: tag, ai, detail });
  const credentials = await openCredentials(ctx, state);
  const model = effectiveModels(ctx, state)?.summarize;
  if (!credentials || !model) return nothing("not_set_up", "Set an AI key to have mail translated.");
  if (state.aiPaused) return nothing("paused", "The AI is paused: no mail is sent to it.");

  const subject = textPieces((await subjectToSend(ctx, thread, sendable)).slice(0, SUBJECT_LIMIT).replace(/\s+/g, " "));
  const from = 1 + count(subject);
  const body = message.html ? htmlPieces(message.html, language.direction, from) : textPieces(message.text ?? "", from);
  if (body.chunks.length === 0) return nothing("working", "This mail has no words to translate.");
  limitRate(ctx, caller);

  // The subject goes with the message's start.
  const requests = body.chunks.map((lines, index) => ({ lines, ...(index === 0 && { subject: subject.chunks.flat() }) }));
  const models = ctx.models.open(credentials);
  const answers = await Promise.all(requests.map(async (part): Promise<Answer> => {
    const request = translationRequest(model, language, part, boundaryId(ctx.host.random.bytes(9)));
    try {
      const answer = await askOnce(ctx, models, request, TRANSLATE_TIMEOUT_MS);
      if (answer === "too_long") {
        await recordUsage(ctx, "translate", model, { failed: true });
        return { failed: "unavailable", detail: "The AI took too long to answer. Try again." };
      }
      await recordUsage(ctx, "translate", model, { usage: answer.usage, generation: answer.generation ?? null });
      return readAnswer(answer.value, [...(part.subject ?? []), ...part.lines]);
    } catch (error) {
      await recordUsage(ctx, "translate", model, { failed: true });
      // Only a service error's own words are kept: never the error, which may hold what was sent.
      const known = error instanceof AiServiceError ? error : new AiServiceError("unavailable", "The AI request failed in an unexpected way.");
      return { failed: known.failure, detail: scrubKey(known.message, credentials.apiKey) };
    }
  }));

  const read = answers.filter((answer) => "pieces" in answer);
  const pieces = new Map(read.flatMap((answer) => [...answer.pieces]));
  if (pieces.size === 0) {
    const failed = answers.find((answer) => "failed" in answer);
    if (failed) return nothing(failed.failed, failed.detail);
    if (read.every((answer) => answer.already)) return { messageId, language: tag, already: true, ai: "working" };
    return nothing("working", "The AI wrote nothing that can be used. Try again.");
  }
  const whole = written(body, pieces, Boolean(message.html));
  const partial = body.cut || read.length < answers.length || read.some((answer) => answer.missing);
  return { messageId, language: tag, ...whole, subject: subject.write(pieces), ...(partial && { partial }), ai: "working" };
}

/** What one request gave: the pieces that may be used, or why there are none. */
type Answer =
  | { pieces: Map<number, string>; already: boolean; missing: boolean }
  | { failed: AiState; detail: string };

/** An answer's pieces, each asked for by that request and fit to be shown; the first given for a number counts. */
function readAnswer(value: unknown, lines: readonly SentLine[]): Answer {
  const answer = (typeof value === "object" && value !== null ? value : {}) as { already?: unknown; pieces?: unknown };
  const asked = new Map(lines.flatMap((line) => line.flatMap((part) => (typeof part === "string" ? [] : [part] as Array<[number, string]>))));
  const pieces = new Map<number, string>();
  for (const piece of Array.isArray(answer.pieces) ? answer.pieces : []) {
    const { id, text } = (piece ?? {}) as { id?: unknown; text?: unknown };
    const source = typeof id === "number" ? asked.get(id) : undefined;
    if (source === undefined || typeof text !== "string" || pieces.has(id as number)) continue;
    const accepted = acceptPiece(text, source);
    if (accepted !== null) pieces.set(id as number, accepted);
  }
  // Some models give the words back as they are instead of saying so.
  const same = pieces.size === asked.size && [...pieces].every(([id, text]) => text === asked.get(id));
  if (same || (answer.already === true && pieces.size === 0)) return { pieces: new Map(), already: true, missing: false };
  return { pieces, already: false, missing: pieces.size < asked.size };
}

function written(body: MailPieces, pieces: ReadonlyMap<number, string>, html: boolean): Pick<Translation, "html" | "text"> {
  return html ? { html: body.write(pieces) } : { text: body.write(pieces) };
}

/** How many pieces a text was taken apart into. */
function count(pieces: MailPieces): number {
  return pieces.chunks.flat(2).filter((part) => typeof part !== "string").length;
}
