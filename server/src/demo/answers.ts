// Demo mode's made-up people write back: a few seconds after a mail goes out, the first person it went to answers in its
// thread, so what new mail does (an alert, a reply in Home) can be seen without a real mailbox. Asked for a code, they
// send one.

import type { OutgoingMessage } from "@usualmail/core";
import type { Host } from "../host.ts";
import type { MemoryMailbox } from "../testing/memory-provider.ts";

export const ANSWERS_AFTER_MS = 8_000;

export function answerMail(host: Pick<Host, "scheduler" | "random">, mailboxes: Iterable<MemoryMailbox>): void {
  for (const mailbox of mailboxes) {
    mailbox.onSent = (message, sent) => {
      const from = message.to[0];
      if (!from || from.email.toLowerCase() === mailbox.address) return;
      host.scheduler.setTimer(ANSWERS_AFTER_MS, () => void mailbox.deliver({
        from,
        subject: /^re:/i.test(message.subject) ? message.subject : `Re: ${message.subject}`,
        text: words(message, host, from.name?.split(" ")[0] ?? from.email),
        ...(sent.messageId !== undefined && { inReplyTo: sent.messageId, references: [...sent.references, sent.messageId] }),
        threadKey: sent.threadKey,
      }));
    };
  }
}

function words(message: OutgoingMessage, host: Pick<Host, "random">, name: string): string {
  if (/\bcode\b/i.test(`${message.subject} ${message.text}`)) {
    const digits = [...host.random.bytes(6)].map((byte) => byte % 10).join("");
    return `Your sign-in code is ${digits.slice(0, 3)} ${digits.slice(3)}. It expires in 10 minutes.`;
  }
  return `Thanks, that came through. Could you tell me by Thursday which of the two dates suits you?\n\nBest,\n${name}`;
}
