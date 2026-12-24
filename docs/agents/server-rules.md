# Server: rules and mail that is already here

How the server does what [the contract](../contract-rules.md) says (0.4.0, no migration). How rules are made, taught and
checked is in [server.md](server.md); the apps' side is [apps-rules.md](apps-rules.md).

## Where things are

| File in `src/` | Holds |
|---|---|
| `service/rule-mail.ts` | Which threads are a rule's mail (`ruleOf`, `mailOf`), how many a match fits (`matchesOf`), sorting again when mail joins (`sortAgain`), sorting what is here (`applyToMail`), what a person sorted by hand (`leftAlone`) |
| `service/rules.ts` | Making, changing and deleting rules; `applyRule`, one rule on one thread |
| `service/actions.ts`, `service/records.ts` | A rule's several actions on a thread in one batch: taken back in rounds, the newest first |
| `sync/sorting.ts`, `sync/ingest.ts` | New mail in a thread says which rule's mail the whole thread is (`Joined`); it sorts once the batch is stored |

## How sorting the mail that is here goes

1. `applyToMail` takes the threads named, if their first incoming message fits, whatever was done with them by hand.
   With `all` it adds every other thread that is the rule's mail.
2. `mailOf` narrows by the thread's sender and the messages' list ids in SQL, then reads the rest's messages 500 threads
   at a time and asks the same `ruleMatches` new mail is asked.
3. It goes on in turns of a hundred threads ([server-bulk.md](server-bulk.md)), one `performAll` for each of the rule's
   actions, all in one `batch`, as the host's background work. Each turn first looks whether the rule is still the one
   the person asked for.
4. `hits` rises with each turn; `rule.changed` is sent once, at the end.

## Choices

- **All of a thread's mail must fit, not only its first.** A rule on "Your parcel" would otherwise archive the person's
  own complaint, and the answer to it, with the shop's next mail.
- **What a person did is read from the records,** not kept in a column: the newest record about where the thread is says
  whether they brought it back. The thread itself says who chose its category and whether it is a task.
- **A rule tried and taken back whole decided nothing.** `undoneState` then puts back who had chosen the category too;
  else the next rule would find every one of those threads sorted by hand. A record taken back alone leaves its batch,
  so it does count.
- **Two actions of one rule can change the same part of a thread** (`stack`, then `done`). The later is undone first,
  and asking for the earlier alone is a `conflict` (`builtOnInBatch`).
- **`anyone`** comes from the lists that tell a payment's sender apart: public mail providers, and platforms whose
  customers send from its own domain.

## Measured (2026-12-24, on the development Mac, the store in a file)

| 1,500 mails of one sender | |
|---|---|
| How many a match fits: by sender, by domain, by the subject alone | 32 ms, 20 ms, 16 ms |
| Sorting them all by a rule of three actions, written back to the memory mailbox | 1.7 s |
| Undoing that, 4,500 records | 2.0 s |

With 6,000 mails, in memory: 43 to 58 ms to say what fits; 4.4 s to sort the 4,318 that were here, 5.0 s to undo it.

## Known corners

- **A list id is looked for in every thread,** without an index of its own. Fine at tens of thousands of messages.
- **A rule by subject alone reads every thread's messages,** 500 at a time with a pause for other calls in between.

## Tests

`rule-joining` (mail that joins a thread, and what a person sorted by hand), `rule-mail` (how much fits, sorting it,
undoing), `rest`; in workerd, `cloudflare/rules`. The rules were broken one at a time; each is noticed but for four no
test tells apart: the page of 500, the domain's boundary in the SQL that only narrows, a second look whether a thread is
out of reach, and a check that a later record still stands.
