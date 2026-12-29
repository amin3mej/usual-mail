// What a translation asks of the AI (docs/contract-translating.md, "What it is asked"): the server's own words, and the
// lines of one message as pieces (pieces.ts) inside the marked data block. Pure: the caller loads the mail
// (translate.ts) and checks what comes back.

import { ADDRESS_STAND_IN, type AI_TRANSLATE_FIELD_WORDS } from "@usualmail/core";
import { z } from "zod";
import type { ObjectRequest } from "../ai/models.ts";
import { dataBlock, dataNotice } from "../ai/prompt.ts";
import type { Language } from "./languages.ts";
import { LINK_STAND_IN, type SentLine } from "./pieces.ts";

/** The shape it is answered in. The server checks every piece itself. */
export const TRANSLATION_SCHEMA = z.object({
  already: z.boolean(),
  pieces: z.array(z.object({ id: z.number(), text: z.string() })),
});

type Item = Partial<Record<keyof typeof AI_TRANSLATE_FIELD_WORDS, SentLine>>;

/** One request's share of a message: its lines, with the subject first in the message's first request. */
export function translationRequest(model: string, language: Language, part: { subject?: SentLine[]; lines: SentLine[] }, id: string): ObjectRequest {
  const items: Item[] = [...(part.subject ?? []).map((line) => ({ subject: line })), ...part.lines.map((line) => ({ line }))];
  return {
    model,
    name: "translation",
    schema: TRANSLATION_SCHEMA,
    instructions: translationInstructions(language, id),
    data: dataBlock(items, id),
    // A person waits for it: never sent twice by itself.
    retries: 0,
    // Three thousand characters in any script, each piece with its number, and room for a model that thinks first.
    maxOutputTokens: 12_000,
  };
}

export function translationInstructions({ name }: Language, id: string): string {
  return [
    `Translate this email into ${name} for the person who received it.`,
    dataNotice(id),
    "",
    'Each item is one line of the email, in order: its "subject", then each "line". A line holds its pieces, each as '
      + "[number, words], and between them what stays as it is: numbers and signs, "
      + `${LINK_STAND_IN} for a link and ${ADDRESS_STAND_IN} for an email address.`,
    "",
    "- The pieces of a line run on: read in their order, with what stands between them, they are whole, natural sentences. "
      + `Where ${name} orders words differently, they move to another piece of the line, as a verb goes to where its sentence `
      + "ends; only the words of a linked or bold piece stay in it. No verb and no full stop gets lost: a piece may begin with "
      + "the words or the full stop that end a sentence, and one may stay empty.",
    "- Answer every piece once, by its number, with its words alone: nothing of what stands between the pieces.",
    `- Natural ${name}, as its writer would put it: the same meaning and the same tone, formal or friendly. Nothing left out, `
      + "added, explained or answered.",
    "- Names of people, companies and products stay as they are, and so do codes, amounts and web addresses.",
    `- "already": true, with no pieces, when all of it is written in ${name} already. Otherwise false, and a piece that is in `
      + `${name} already is given back as it is.`,
    "- Plain text, no markup.",
  ].join("\n");
}
