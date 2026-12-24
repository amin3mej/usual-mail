// Who owes an answer on a thread as served (docs/contract-answers.md), from what is stored of it. Pure: the thread's state
// works it out with every change (service/state.ts).

import type { AnswerOwedBy } from "@usualmail/core";
import type { AnswerFacts } from "../db/index.ts";

/** Only once it is time and the mail asked something, and unless "No reply needed" was said of that mail. */
export function servedAnswer(facts: AnswerFacts | null, noAnswerFor: string | null): AnswerOwedBy | null {
  return facts?.asked === true && facts.messageId !== noAnswerFor ? facts.owedBy : null;
}
