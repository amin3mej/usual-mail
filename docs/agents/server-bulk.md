# Server: many mails at once, and one sender's mail

How the server does what the contract says of [batches](../contract.md#actions-and-undo),
[one sender's mail](../contract-senders.md) and [write-back](../contract-sync.md#write-back) (0.4.0, migration
`0035_batches`). The apps' side is [apps-bulk.md](apps-bulk.md), the mailboxes' [mail.md](mail.md) ("Changes that go
together").

## Where things are

| File in `src/` | Holds |
|---|---|
| `service/act.ts` | `act` on up to 200 threads, `undoBatch`, and letting in or blocking a sender by address (`decideSender`) |
| `service/actions.ts` | The engine: `performAll` plans every thread's change, then commits them together; `undoRecords` the same way back |
| `service/turns.ts` | `inTurns`: long work a hundred threads at a time (`AT_ONCE`), each with a turn of the lock of its own |
| `service/sender-mail.ts` | How much a sender's mail is, its threads, one action for all of it |
| `service/refusals.ts` | `failRecord` and `failUndo`: what the mailbox refused, put back |
| `service/store.ts` | Many threads read and saved in a few statements (`getThreads`, `threadStates`, `saveThreadStates`) |
| `sync/writebacks.ts` | `WriteBacks`: which write-backs wait, one run for all that wait, those held for a paused inbox |
| `sync/writeback.ts` | What to ask of a mailbox (`planOps`) and storing what it answered (`recordResults`) |
| `demo/issues.ts` | The demo's newsletter with 90 earlier issues, so there is something to clear out |

## How an action on many goes

1. `act` checks every thread before it changes any, so a refusal changes nothing. Among several, one that went to the
   trash or left the mailbox meanwhile is left out; named alone, it is still a `conflict`.
2. `performAll` reads the threads together, works each change out in memory, and writes threads, records, corrections
   and what they retire in a few statements. **Allowing or blocking a sender goes one thread after another,** since each
   reaches all of that sender's threads. A rule's part of the mail names one sender many times: `settled` remembers
   those done, so their mail is read once (900 threads of one sender: 27 s before, 0.4 s now).
3. Each thread keeps its own record. More than one thread named gives them a `batch`, also when only one of them
   changed.
4. The write-back is asked for once per record. The inbox's next run takes all that wait and sends what differs.

`actOnSender` reads the ids first, then does the same in turns, a hundred at a time. It runs as the host's background
work, so it goes on when the caller is gone. `undoBatch` checks every record first, then takes them back in turns,
newest first; a record that can't be undone any more is named in `left`.

## Refusals

A mailbox refuses one of two things of a thread: its read flag, or where it is kept (`askedOf` in `service/state.ts`). A
run collects them by thread, then fails the records that asked for that, newest first, in turns too. A record undone
while it still waited asked for nothing (`neverAsked`); without that, a later action's refusal marked it failed.

## Choices

- **A turn of the event loop between two parts, not only of the lock.** libSQL's local client answers at once, so its
  awaits never let a request in. Without the timer, 1,500 mails kept every other call waiting.
- **A sender is counted from the stored mail each time.** No counters to keep right: 4 to 6 ms with 1,500 mails.
- **A sender's mail is the threads they began.** Taking threads they only wrote into would delete other people's
  conversations.
- **`actOnSender` answers with numbers, not threads.** 1,500 threads are megabytes; they come as events.

## Measured (2026-12-24, on the development Mac, 1,500 mails of one sender)

| | Before | Now |
|---|---|---|
| Archiving, 200 a call: in memory, in a file | 3.75 s, 4.15 s | 0.51 s, 0.93 s |
| Writing it back to the memory mailbox | 2.0 s, 2.3 s | 0.08 s, 0.36 s |
| `actOnSender`, all of them | not there | 0.60 s, 0.71 s |
| Undoing: 600 one by one, all 1,500 as a batch | 2.3 s, 2.4 s | 0.59 s, 0.69 s |
| Memory at its highest | 1.7 GB | 430 to 470 MB |

Worked out from Gmail's quota, not measured: trashing 4,000 mails took 80,000 units, some 17 minutes; it takes 200 now.

## Known corners

- **A tidy-up's refusal is only logged.** A read asked for on a mail whose trash was refused goes out with the run that
  puts the mail back; if the mailbox refuses that too, no record says so.
- **An allow or a block keeps every thread it changed in its one record** (some 1.5 kB each), as before 0.4.0. On
  Cloudflare, where a row holds about 8 MB, a sender with some 5,000 open threads wouldn't fit.

## Tests

`batches`, `turns`, `changes-together` (one call against the same calls one by one, for every action), `writebacks`,
`sender-mail`, `senders`, `corrections`, `avatars-service`, `service-trust`, `rest` and `demo-issues`; in workerd,
`cloudflare/senders`. About 150 rules were broken one at a time; each is noticed, but for a few no test can tell apart.
