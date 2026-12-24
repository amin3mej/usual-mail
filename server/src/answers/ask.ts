// The one question the AI is asked about answers owed (docs/contract-answers.md, "Did it ask something"): whether the
// writer of a thread's newest mail waits for an answer. Asked on the categorize job's model, once for a message, only when
// nobody has answered it for a while. It carries the fields core's words name (`AI_ANSWER_FIELD_WORDS`) and nothing else.

import { AI_ANSWER_FIELD_WORDS, CATEGORIZE_TEXT_LIMIT, NAMELESS_SENDER, OWN_SENDER, SUBJECT_LIMIT } from "@usualmail/core";
import type { ChoiceRequest } from "../ai/models.ts";
import { cutWithoutAddresses, dataBlock, dataNotice } from "../ai/prompt.ts";

export interface AnswerQuestion {
  subject: string;
  /** The inbox itself wrote it. */
  outgoing: boolean;
  /** The message's own words (`ownWords`). */
  words: string;
}

export const WAITS = "waits";
export const SETTLED = "settled";

/** The two answers, with what each means: the server's words, never mail. */
export const ANSWER_OPTIONS: ChoiceRequest["options"] = [
  {
    value: WAITS,
    description: "The writer can't go on, or can't be sure, until somebody answers: they ask a question, ask for something "
      + "to be sent, done, decided or confirmed, propose a date or an offer, or ask for news on something they asked before.",
  },
  {
    value: SETTLED,
    description: "Nobody has to answer: thanks, a yes, a confirmation, a closing word, an answer that settles the matter, "
      + "news or a file sent for information, or an offer to help if there are questions.",
  },
];

/** What the question asks, around the data block whose id it names. */
export function answerInstructions(id: string): string {
  return [
    "Decide whether the person who wrote this email is now waiting for an answer to it.",
    `"from" is "${OWN_SENDER}" when the owner of the mailbox wrote it and "${NAMELESS_SENDER}" when somebody else did.`,
    dataNotice(id),
    `Judge only what this one message says. Choose exactly one; when it isn't clear, choose ${SETTLED}.`,
  ].join(" ");
}

export function answerRequest(model: string, question: AnswerQuestion, id: string): ChoiceRequest {
  const item: Record<keyof typeof AI_ANSWER_FIELD_WORDS, string> = {
    subject: cutWithoutAddresses(question.subject, SUBJECT_LIMIT),
    from: question.outgoing ? OWN_SENDER : NAMELESS_SENDER,
    text: cutWithoutAddresses(question.words, CATEGORIZE_TEXT_LIMIT),
  };
  return { model, instructions: answerInstructions(id), data: dataBlock([item], id), options: ANSWER_OPTIONS.map((option) => ({ ...option })) };
}

/** Whether its writer waits, or null when the answer is none of the two. */
export function acceptWaits(answer: string | null): boolean | null {
  return answer === WAITS ? true : answer === SETTLED ? false : null;
}
