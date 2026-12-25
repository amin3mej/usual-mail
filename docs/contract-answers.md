# Answers owed

Part of [the contract](contract.md). Who is waiting on whom (the owner's order of 2026-12-23): the mail people forget
to answer, and the mail they forget was never answered. Two lists fill themselves, across every inbox: **You owe a
reply** and **They owe you a reply**. The shapes are in `core/src/answers.ts`. An app shows them on its To reply page.

## What owes an answer

Only a thread's **newest message a person sees** counts, and one side at most owes an answer to it.

- **You owe a reply** (`answerOwedBy: "you"`): a person wrote it. Not mail that looks machine-sent, not a mailing
  list's (a `List-Id`), not from an address nobody reads (`noreply@…`), not from one of the person's own inboxes or its
  other addresses, and not mail that has the inbox only in Cc. Mail that names the inbox nowhere (forwarded, or in Bcc)
  counts.
- **They owe you a reply** (`answerOwedBy: "them"`): the inbox wrote it, to somebody (To) who isn't one of the person's own
  addresses, nobody's (`noreply@…`) or blocked. Not an automatic answer.

Then two things must hold:

1. **It has waited long enough:** one working day for a person who wrote, three for the people the inbox wrote to
   (`ANSWER_DUE_WORKING_DAYS`). Saturdays and Sundays don't count, in the time zone the server runs in: a mail of Friday
   16:00 is due on Monday at 16:00, and one of Saturday when Monday is over.
2. **It asked something.** Thanks, a closing word or news for information leave nobody waiting. Plain rules decide who and
   when; the server's AI only this one thing ([below](#did-it-ask-something)).

After 30 days (`ANSWER_KEPT_DAYS`) an unanswered mail leaves by itself: the lists are for what can still be answered.

`Thread.answerOwedBy` is absent until all of that holds, so an app needs no clock and no rule of its own. The wait began
at the thread's `lastMessageAt`. Nothing changes in the mailbox: no label, no folder.

## The lists

`answers` (`GET /v1/answers?owedBy=you` or `owedBy=them`, with the lists' `inboxId`, `limit` and `cursor`), the longest
waiting first: by `lastMessageAt`, oldest first, equal times by id, ascending. `ServerInfo.answers: true` says a server
has them. An agent sees the inboxes it may read.

| List | Holds |
|---|---|
| `you` | Threads with `answerOwedBy: "you"` in `conversation` or `unknown` that aren't screened, done, on "Reply later" or waiting to come back |
| `them` | Threads with `answerOwedBy: "them"` that aren't screened, on "Reply later" or waiting to come back, whatever their category, **done ones included**: mail the inbox wrote is done from the start |

- **"Reply later" is left out of both,** since interfaces show the stack and the two lists on one page, and a thread is
  shown once. The page's number is the three together.
- **Marking a thread done** takes it off "You owe a reply": the person has dealt with it. It doesn't answer for the
  others, so it stays on "They owe you a reply".
- `counts.answers` holds how many threads each list has (`{ you, them }`).
- A thread that came to a list, or left one because its time passed, is sent like any change (`thread.changed`).

## No reply needed

`{ kind: "no_answer" }`: nobody owes an answer on this thread's newest mail. The thread leaves its list and nothing else
about it changes. It is remembered for that mail: newer mail in the thread is looked at anew. It can be undone, a person or
an agent the inbox trusts may do it, and a rule may not hold it.

Answering is the other way off a list. Sending a reply makes the inbox's own mail the newest one, so the wait starts on the
other side; an answer that arrives does the same.

## Did it ask something

Asked once for each newest message, when its time has come and not before: most mail is answered by then.

- **With an AI key,** the server asks the categorize job's model whether the writer waits for an answer, for a thread
  that isn't done ([what leaves the server](contract-ai.md#what-leaves-the-server)). If the AI hasn't answered within an
  hour, or its answer can't be used, the server's own reading decides.
- **The server's own reading** decides without a key, while the AI is paused, and always for a thread that is done, since
  mail in those is never sent to an AI. It reads the message's own words, without the mail quoted under them: a question
  mark asks something, and so does a request in one of seven languages ("could you send", "let me know", "bitte schicken
  Sie"). A polite ending ("let me know if you have any questions") doesn't.

The answer is kept with the message it was given for, never shown and never sent anywhere.

## When the server looks

Mail joining or leaving a thread starts its wait anew. A thread that wasn't a candidate when its time came (done,
screened, filed as a newsletter) is looked at again when that changes. A server updated from an older version looks at
the mail of the last 30 days once, and at each start at the conversations of the last seven days that an older version
stored mail in, should one have run in between.
