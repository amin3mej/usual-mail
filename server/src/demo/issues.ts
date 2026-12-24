// A sender with a long history in the demo (docs/contract-senders.md), which the sample, of a few days' mail, doesn't
// have: a newsletter's earlier issues, a week apart, read and archived but for the latest two.

import type { Message, SampleData, Thread } from "@usualmail/core";

const WEEK_MS = 7 * 24 * 60 * 60_000;
const TOPICS = ["shipping small", "release notes people read", "naming things", "the case for boring tools", "deleting code", "what makes a good review", "working in the open", "estimates", "tests that tell you something"];

/** The sample with this many issues before the one it holds. */
export function withPastIssues(sample: SampleData, count = 90): SampleData {
  const newest = sample.threads.find((thread) => /, issue \d+$/.test(thread.subject));
  const message = sample.messages.find((m) => m.threadId === newest?.id);
  if (!newest || !message) return sample;
  const [title, latest] = newest.subject.split(", issue ") as [string, string];
  const threads: Thread[] = [];
  const messages: Message[] = [];
  for (let back = 1; back <= count; back += 1) {
    const issue = Number(latest) - back;
    const topic = TOPICS[back % TOPICS.length]!;
    const words = `This week: ${topic}, a reader's question about ${TOPICS[(back * 4 + 1) % TOPICS.length]}, and three tools we liked.`;
    const date = new Date(Date.parse(message.date) - back * WEEK_MS).toISOString();
    const subject = `${title}, issue ${issue}`;
    threads.push({
      ...newest,
      id: `thr_issue_${issue}`,
      subject,
      snippet: words,
      summary: `${topic[0]!.toUpperCase()}${topic.slice(1)}, a reader's question, and three recommended tools.`,
      lastMessageAt: date,
      unread: false,
      done: back > 2,
    });
    messages.push({
      ...message,
      id: `msg_issue_${issue}`,
      threadId: `thr_issue_${issue}`,
      date,
      subject,
      text: words,
      html: `<h1>Issue ${issue}</h1><p>${words}</p>`,
      unread: false,
    });
  }
  return { ...sample, threads: [...sample.threads, ...threads], messages: [...sample.messages, ...messages] };
}
