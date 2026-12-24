# One sender's mail

Part of [the contract](contract.md). Everything one sender has sent an inbox, as one thing (the owner's order of
2026-12-23): how much it is, the mail listed, and one action for all of it. People have thousands of mails from senders
they never read, and mail apps hand them out fifty at a time. The shapes are in `core/src/senders.ts`. All of it is a
person's: an agent is answered `needs_person`.

`ServerInfo.senderMail: true` says a server has it.

## Which mail is a sender's

**The threads they began:** `Thread.sender`, the address of a thread's first incoming message, in one inbox, compared
without case. Trashed threads and threads gone from the mailbox are left out.

- A thread somebody else began stays that person's, whatever this sender wrote into it, so archiving or deleting all of
  a sender's mail never takes somebody else's conversation with it.
- The same address in two inboxes is two senders: each inbox decides whom it lets in, and so it is here.
- **Only what the server holds counts.** An inbox's first sync takes the last days asked for
  ([sync](contract-sync.md#sync)); older mail is still in the mailbox, and none of this reaches it. An app says so
  beside the number.

## How much it is

`senderMail` (`GET /v1/senders/mail?inboxId=…&address=…`) answers a `SenderMail`:

| Field | Holds |
|---|---|
| `name`, `avatar` | The name their newest mail gives, and their picture by the rules on their threads ([sender pictures](contract-avatars.md)); each absent when there is none |
| `standing` | `let_in`, `blocked`, or `new`: nobody has decided, so their mail is screened |
| `threads`, `open`, `unread` | The threads they began; of those, the ones that aren't done; of those they began, the unread ones |
| `messages` | How many messages they wrote in them |
| `firstAt`, `lastAt` | Their first and their newest message in them; `null` when the server holds none |
| `unsubscribe` | How asking them to stop stands, once a person asked ([unsubscribing](contract.md#unsubscribing)) |

An address the inbox never heard from isn't an error: every count is 0. `invalid` when it isn't an address, `not_found`
for an inbox the caller can't see. It is counted from the stored mail each time; an app asks again when one of the
sender's threads changes.

`senderThreads` (`GET /v1/senders/threads`, the same two fields with the lists' `limit` and `cursor`) lists the threads,
newest first: done, screened, stacked and snoozed ones included.

## One action for all of it

`actOnSender` (`POST /v1/senders/actions` with `{ inboxId, address, action }`) does one action to every thread it would
change: `done`, `read` or `trash` (`SENDER_ACTIONS`; any other is `invalid`). It is exactly that action on each thread,
by the person, through the same engine: each thread gets its own record, is written back, and can be undone alone.

- **The records share one `batch`,** which the answer names, so all of it is one undo
  ([actions and undo](contract.md#actions-and-undo)).
- **It answers when all of it is done here,** with how many threads changed and the sender as they are now. The threads
  and records aren't in the answer, since there may be thousands: they come as `thread.changed` and `action.recorded`.
- **It takes the threads there are when it starts.** Mail that arrives while it runs is left alone.
- **It goes a hundred threads at a time,** so other calls are answered in between, and it goes on to the end when the
  app that asked is gone.

A paused inbox changes here at once and in the mailbox once it is resumed, as with any action. What a mailbox refuses
is put back thread by thread; the rest stands ([write-back](contract-sync.md#write-back)).

## Blocking them, with or without mail

`blockSender` (`POST /v1/senders/block` with `{ inboxId, address }`) blocks a sender by address, the way `allowSender`
lets one in ([blocked senders](contract.md#blocked-senders)): exactly `block_sender` on their newest thread that isn't
trashed or gone, recorded and undoable there, and answered with an `ActResult`. With no such thread left, as after
deleting all of their mail, they are blocked without a record; `allowSender` is the way back. A sender who is blocked
already changes nothing. Blocking decides about the mail to come and archives what is there; it deletes nothing.
