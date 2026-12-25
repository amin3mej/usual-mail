# Server: alerts

How the server does what [the contract's alerts page](../contract-alerts.md) says (0.4.0, migration `0031_alerts`). The
relay that hands them to Apple is [relay.md](relay.md); the apps' side is [apps-alerts.md](apps-alerts.md). Built and
tested on Node and in local workerd; no real mailbox has raised one and no push has gone through Apple yet.

## Where things are

| File in `src/alerts/` | Holds |
|---|---|
| `decide.ts` | `mailArrived` (notes a stored message that may alert), `decide` (what a waiting one raises: a kind, nothing, or `wait` while the screening gate judges it) |
| `queue.ts` | `Alerts`, what the rest of the server calls (`ctx.alerts`); `nextAlertDue` for the engine's timer; `recentAlerts` (`GET /v1/alerts`) and its rule for what still tells |
| `words.ts` | `compose`: an alert's title, subtitle and body, from the store each time |
| `mail.ts` | A row's message, thread and inbox, and the sign-in link the pill would show |
| `settings.ts` | Each inbox's choice (`alertsOf`, `changedAlerts`) and the chosen senders |
| `seal.ts` | Sealing with the phone's key, cutting an alert to Apple's size, `collapseId` |
| `push.ts` | A phone's registration, `Pushes` (one send per phone, two more tries), the test alert |

One table, `alerts`, holds both states: a row with `due_by` waits to be decided, one without was raised. A raised row is
its ids, kind and time only, kept a day. `alert_senders` holds the chosen senders, `inboxes.alerts` each inbox's choice as
JSON (null: the defaults), `devices.push` a phone's registration, sealed.

## From a message to an alert

1. The sync stores a new message (`sync/ingest.ts`) and notes it in the same batch, under the lock.
2. It is decided by whichever comes first: the AI's work on its thread (`ai/runner.ts`), at once when no AI will look at it
   (`sync/engine.ts`) or the AI can't run (`settleAll`), or 45 seconds later at the engine's one timer (`fire`).
3. `decide` reads the thread as it is then, so mail read, filed or trashed meanwhile raises nothing.
4. `#keep` marks the row raised and composes the words under the lock; `alert.raised` goes to people's devices, then each
   registered phone gets its push, outside the lock.

Come-backs (`sync/engine.ts`) and failed sends (`sending/queue.ts`) are raised directly.

## Choices

- **One row per thread waits.** A second mail before the first is decided takes its place, so a burst rings once.
- **An alert that can't be made never fails the mail:** the error is logged without the alert's words.
- **The registration is read again before each try,** so a phone removed between two tries gets nothing, and an answer of
  `gone` never drops a newer registration (the row is changed only if it still holds the one that was sent with).
- **Cutting to size is linear.** `fitted` cuts the body, then the subtitle, then the title by whole characters until the
  sealed text fits; a name made of endless combining marks held up nothing in the test for it.
- **`Hooks.timersChanged`** re-arms the engine's timer after waiting rows change, as held sends do.

## In demo mode

Made-up people write back (`src/demo/answers.ts`): eight seconds after a mail goes out, the first person it went to answers
in its thread; a mail that mentions a code is answered with a sign-in code. The sample's IMAP inboxes tell of new mail at
once, its Gmail one is polled each minute, as real ones are. So an alert can be tried from end to end without a mailbox:
write from Harbor & Pine, close the window and wait. Northwind alerts on weekdays from 08:00 to 18:00 in Berlin only, on
purpose.

## Tests

`test/alerts.test.ts` (what raises one, the wait for the AI, each inbox's choice, hours, who hears it),
`alerts-push.test.ts` (registering, sealing, retries, sizes, the routes) and `alerts-relay.test.ts` (the real relay's code
between the real server and a stand-in for Apple, up to what the phone opens). `ctx.relayFetch` is the seam. With the
manual clock, `whenIdle()` comes before a tick, or the work the tick should time hasn't started. While a test holds the
AI's answer, `whenIdle()` never comes: it waits with `until(...)` (`test/helpers.ts`), never for a number of event loop
turns, because the AI key is read on another thread. Fifty turns were enough on a Mac and too few on GitHub's runner
(2026-12-25); the whole server suite passes with 8 ms added to every WebCrypto call.
