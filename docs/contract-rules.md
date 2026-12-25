# Rules and the mail already here

Part of [the contract](contract.md). What a rule does with a thread that already exists: mail that joins one, and the
mail an inbox held before the rule was made (the owner's order of 2026-12-23: "always do this for this sender" on any
mail, and one page per company that lists what it has learned). How a new thread is sorted, who may make a rule and
which of two rules wins is in [rules and learning](contract.md#rules-and-learning). The shapes are in
`core/src/rules.ts`.

`ServerInfo.ruleMatches: true` says a server has it. An older one takes and lists rules, and runs them for new threads
only.

## A rule's mail

**A thread is a rule's mail when every incoming message in it fits the rule's match, and the inbox wrote none of the
others.** Trashed threads and threads gone from the mailbox are never it. Mail from a sender blocked in the inbox is
passed over, since it changes nothing a person sees.

So a rule never hides somebody else's word, or an answer to the person's own mail, because the thread it is in began
with a mail the rule fits. A new thread mostly holds one message, and is then judged by that one.

## Mail that joins a thread

A mailbox puts mail with the same subject, or that names an earlier one, into one thread: a shop's "Your parcel is on
its way" every week. **A rule sorts such mail like the first.** When mail joins a thread, and one rule is the first
enabled one that fits every message in it, in the order rules are checked, that rule's actions are applied to the thread
again. Without it, "always archive this" would hold until the sender's second mail.

- It is recorded as the first time was: one record for each action that changed the thread, the rule as its actor.
- `hits` counts threads, so it rises only when the rule hadn't sorted this one before.
- In every other thread no rule runs, and the mail brings the thread back from done, as [sync](contract-sync.md#sync)
  says.
- What a person sorted by hand stays (below).

## What a person sorted by hand stays

Whenever a rule comes to a thread that was sorted before, it leaves alone what a person decided about it:

| The rule would | It doesn't, when |
|---|---|
| `categorize` | a person chose the thread's category |
| `done`, `trash`, `stack` | the thread is on a stack or waiting to come back; or the last to place it was a person who brought it back: `not_done`, `unstack`, `come_back`, `cancel_come_back`, or undoing what a rule, an agent or the AI had done with it |
| `task`, `not_task` | a person said whether it is a task |

It also brings nothing back from done: `stack` and `task`, which would, leave a done thread alone.

A person's own `done` or `trash` is no reason to leave a thread alone, since the rule agrees with it.

## The mail already here

**How much a match fits.** `ruleMatches` (`GET /v1/inboxes/:id/rules/matches`, the match's fields in the query: `from`,
`domain`, `listId`, `subjectContains`, `to`, `automated=true` or `false`; at least one) answers how many threads are its
mail, and the newest three of them, so a person sees what a rule would sort before making it. Older mail that is only in
the mailbox isn't counted ([sync](contract-sync.md#sync)). `anyone: true` says that anybody can have an address at the
match's `domain` (gmail.com, or a platform whose customers send from its own domain), so an app doesn't offer it as one
company's.

**Sorting it.** `applyRule` (`POST /v1/rules/:id/apply`) does a rule's actions to mail the inbox holds:

- `threadIds`, at most 200: the mail the person was looking at. It is sorted whatever they had done with it by hand, as
  long as its first incoming message fits the rule; one that doesn't fit is left alone.
- `all: true`: every thread that is the rule's mail, except what a person sorted by hand.

It is a person's own wish, so it is applied whatever the inbox's trust and whoever made the rule, with the rule as the
actor and its text as each thread's `reason`. At least one of the two is needed (`invalid`), and the rule has to be on
(`conflict`).

- **One step of undo.** The records share one `batch`, named in the answer; `undoBatch` puts every thread back exactly
  as it was, who had chosen its category and what the AI had read of a payment included, so trying a rule and taking it
  back leaves nothing behind. (A rule that lets in or blocks a sender is the exception: undoing that goes by its own
  rules, in [actions and undo](contract.md#actions-and-undo).) Each record can be undone alone too, the later first
  where two of the rule's actions changed the same part of a thread (`conflict`); that thread then counts as brought
  back by hand.
- **It answers when all of it is done here,** with how many threads changed and the rule, whose `hits` count them. The
  threads and records come as events. It goes a hundred threads at a time and on to the end when the app that asked is
  gone; when the rule is changed, switched off or deleted meanwhile, it stops there.
- **It lets nobody in and unscreens nothing:** a screened thread it sorts stays screened, unless the rule itself lets
  the sender in.

Both are a person's: an agent is answered `needs_person`.
