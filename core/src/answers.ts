/**
 * Answers owed (docs/contract-answers.md; the owner's order of 2026-12-23): who is waiting on whom. A thread whose newest
 * mail asks something and has gone unanswered is listed, on one of two lists: the answers the reader owes, and those owed
 * to them. The server decides both, so an app needs no clock: `Thread.answerOwedBy` is there only once it is time.
 */
import type { ListQuery } from "./service.ts";

/** Who owes the answer: `you`, the person whose inbox it is, or `them`, whoever the inbox wrote to. */
export type AnswerOwedBy = "you" | "them";
export const ANSWER_OWED_BY = ["you", "them"] as const satisfies readonly AnswerOwedBy[];

/**
 * How many working days (Monday to Friday, where the server runs) a mail goes unanswered before its thread is listed: a
 * person who wrote has waited one; the people the inbox wrote to get three.
 */
export const ANSWER_DUE_WORKING_DAYS: Readonly<Record<AnswerOwedBy, number>> = { you: 1, them: 3 };

/** How many days after it was sent an unanswered mail leaves the lists by itself. */
export const ANSWER_KEPT_DAYS = 30;

/** The lists' names, as every interface shows them. */
export const ANSWER_LIST_NAMES: Readonly<Record<AnswerOwedBy, string>> = {
  you: "You owe a reply",
  them: "They owe you a reply",
};

/** `answers`: one of the two lists, for the inboxes the caller may see. */
export interface AnswersQuery extends ListQuery {
  owedBy: AnswerOwedBy;
}
