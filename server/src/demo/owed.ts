// Who owes an answer in the demo (docs/contract-answers.md): what the sample says of a thread, stored as the server would
// have worked it out. The mail of the sample's last day is looked at by the server itself, as its time comes; older mail
// keeps the sample's word, whatever weekday the demo is started on.

import type { SampleData, Thread } from "@usualmail/core";
import { answerGoneAt } from "../answers/due.ts";
import type { ThreadRow } from "../db/index.ts";

const DAY_MS = 24 * 60 * 60_000;

export function seedAnswer(sample: SampleData, thread: Thread, at: (time: string) => number): Partial<Pick<ThreadRow, "answer" | "answerOwedBy" | "answerLookAt">> {
  const newest = sample.messages.filter((message) => message.threadId === thread.id).sort((a, b) => a.date.localeCompare(b.date)).at(-1);
  if (!newest) return {};
  if (!thread.answerOwedBy) return Date.parse(sample.now) - Date.parse(newest.date) < DAY_MS ? { answerLookAt: 0 } : {};
  const sent = at(newest.date);
  return {
    answer: { messageId: newest.id, owedBy: thread.answerOwedBy, at: sent, asked: true },
    answerOwedBy: thread.answerOwedBy,
    answerLookAt: answerGoneAt(sent),
  };
}
