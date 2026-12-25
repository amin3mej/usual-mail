# Server: answers owed

How the server does what [the contract's page](../contract-answers.md) says (0.4.0, migration `0033_answers`). The apps'
side is [apps-answers.md](apps-answers.md). Built and tested on Node and in local workerd; no real mailbox has filled the
lists yet.

## Where things are

| File in `src/answers/` | Holds |
|---|---|
| `due.ts` | Working time: when a mail is due (Monday to Friday, in the server's time zone, clock changes included) and when it leaves the lists |
| `owed.ts` | Who would owe an answer to a message by the plain rules (`whoOwes`), and whether the lists could hold its thread (`mayBeListed`) |
| `words.ts` | A message's own words (`ownWords`: no quote, no forwarded mail, no signature) and whether they ask something (`asksSomething`) |
| `ask.ts` | The one question to the AI |
| `settle.ts` | When a thread is looked at and what comes of it |
| `served.ts` | `Thread.answerOwedBy` from what is stored |

The lists and counts are in `service/lists.ts` and `service/counts.ts`, the action in `service/actions.ts` and
`service/state.ts`, the question's place in the AI's work in `ai/process.ts` and `ai/work.ts`.

## What a thread stores

| Column | Holds |
|---|---|
| `answer` | The newest message a person sees, who would owe an answer to it, since when, and whether it asked something: `true`, `false`, or `null` while nobody has said |
| `no_answer_for` | The message "No reply needed" was said of |
| `answer_owed_by` | What is served, worked out with every change of the thread's state (`saveThreadState`) |
| `answer_look_at` | When to look again; empty when there is nothing to look at |
| `answer_ask` | The AI is to be asked |

## The life of a wait

1. Mail joins or leaves a thread: `answerMailChanged` stores the newest message and when it is due. Nothing is judged.
2. The engine's one timer (`nextAnswerLook`, `settleAnswers`, 50 threads at a time) looks when it is due. A thread the
   lists couldn't hold then (done, screened, a newsletter) is left without a next look; moving it looks again.
3. With an AI key and a thread that isn't done, `answer_ask` is set and the AI's work picks the thread up as urgent. An
   hour later the timer comes back, and the server's own reading decides if the AI hasn't.
4. Once asked, it is served until 30 days have passed. `asked: false` is final for that message.

An older version that ran on the store in between knew of no answers. At a start, `lookAtStoredMail` (`db/upgrade.ts`)
sets a look for every thread it stored mail of the last seven days in: one it began, and one whose wait was over.
`answersAtStart` does it for an older thread that waits for a look and got mail since.

## Choices

- **Judged when it is due, never on arrival.** Most mail is answered within a day, so most is never sent to the AI for
  this.
- **Done threads are read by the server alone,** so the promise that the AI never sees them stands. Nearly all of "They
  owe you a reply" is done threads: the plain reading matters there. On 40 made-up mails in seven languages it was right
  37 times, the AI's question on a small model 40 times (2026-12-24, one run; not real mail).
- **Every pattern in `words.ts` has bounded gaps,** since a message is read under the server's lock. A test reads
  adversarial text of 200,000 characters.
- **Undoing a block looks again** (`answersAnew`): whom the person waits for changed.

## Tests

`answers-due`, `answers-words`, `answers` (who, when, the action, undo), `answers-lists`, `answers-ai` (the question, what
it carries, the hour, pausing) and `migration-0033`. 33 rules were broken one at a time: 32 failed a test, and the last is
covered by a second guard. The demo fills both lists on any weekday (`src/demo/owed.ts`).
