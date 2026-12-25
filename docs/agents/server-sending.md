# Server: writing and sending

How the server does what [the contract's sending page](../contract-sending.md) says (0.4.0, migrations `0030_sending`
and `0037_sent_drafts`).
Built and tested against the in-memory mailbox, mail's fake Gmail and its IMAP test servers, on Node and in local
workerd. Not run against a real mailbox yet.

## Where things are

| File | Holds |
|---|---|
| `src/service/drafts.ts` | Writing, changing, deleting and listing drafts, looking one up (`oneDraft`); a draft's files as the service shows them; the sent draft kept a day for its note; that one which is gone was sent (`requireDraft`) |
| `src/sending/queue.ts` | `sendDraft`, `unsendDraft`; the sends held until their time (`nextHeldSend`, `startDue`); `deliver` (read the files, write the mail, hand it to the provider, `finish`); `failStoppedSends`; what the server remembers of its own mail (`sentByServer`, `pruneSentIds`) |
| `src/sending/write.ts` | The mail's words as text and as HTML: the person's plain words, the signature, the quoted or forwarded mail ([below](#a-quoted-or-forwarded-mails-words)) |
| `src/sending/files.ts` | A draft's files: kept in rows of at most 1 MB (`draft_file_parts`, for Cloudflare's 2 MB row limit), the forwarded mail's read from the mailbox when it goes out |
| `src/sending/names.ts` | `sendingOf` (an inbox's addresses and names), `sendAddress` (`invalid` for one it doesn't have), `replyFrom` (the address an answered mail came to) |
| `src/sending/mailbox.ts` | Asking the mailbox which addresses it sends from, after a good sync, at most every `ADDRESSES_KEPT_MS` (6 h) |
| `src/sending/people.ts` | Whom to write to, from the stored mail |

Columns: `inboxes` has `sender_name`, `signature`, `send_aliases` (what the person set) and `mailbox_addresses` (what the
mailbox said); `drafts` has `from_email`, `quote`, `forward_of`, `dropped_files` (the forwarded mail's files taken off),
`send_at`, `sent_by`, `sent_tz`; `draft_files` and `draft_file_parts` hold the added files. The limit is `HostLimits.draftFileBytes`: 25 MB on Node, 10 MB on Cloudflare.

## How a held send goes out

- `sendDraft` with a time writes `queued` and `send_at` under the lock and re-arms the engine's one timer
  (`Hooks.timersChanged`), which wakes for the next sync, wake-up or held send, whichever is first.
- When it wakes, `startDue` marks every draft that is due `sending` **under the lock, before the timer is armed again**,
  so no draft is taken twice, then `deliverAll` hands them over outside it. A mail over `SEND_LATE_MS` late, or whose
  inbox is paused, is `failed` in words instead.
- A stop between the two leaves `sending`; the next start makes it `failed`, saying it may have gone out. Nothing is
  ever sent again by itself.
- Removing an inbox, or the server stopping, waits for the mails on their way out (`Hooks.sending`) before the
  provider's connection closes.
- `finish` first writes, in one batch, that the draft is `sent`, that its files are gone, and the key a copy of the mail
  is known by (`sentKey`, over what the provider says it sent: `SendResult.content`) with the draft's id beside it
  (`sent_message_ids.draft_id`), so there is no moment when a sent draft is neither there nor remembered. Then it lets
  the recipients in and marks a To reply thread done as the person, unless somebody else's mail came into it after they
  pressed send. The reply itself may be back from the mailbox before the send has answered: it doesn't count (fixed
  2026-12-24, when a held reply stayed on To reply).

## A quoted or forwarded mail's words

- They come from the mail as it is stored, never from `modelText`: that is the text cleaned for a model, its links cut
  to their site and its spaces collapsed. Until the review of 2026-12-25 `write.ts` read that one, so forwarding a
  plain-text mail broke every link in it (never released).
- `mailText` takes the text part as it came. It takes the HTML's words with their links (`@usualmail/mail/text`) where
  there is no text part, a stub or HTML source, and where the text part says exactly the HTML's words without its links:
  that is what mail stores for a message that came without one.
- In the HTML form of a text, runs of spaces are kept, a tab goes on at the next eighth column, and a text over 200,000
  characters is one `<pre>` block, since a tag for each line could make it many times as long.
- A stranger's text runs through these patterns as it came, so each reads it once: mail addresses are bounded and
  punctuation after a link is taken off from its end. `ai-linear` runs `writeMail` on every 1 MB body.

## Choices

- **The person's words stay plain text** and the server makes the HTML. An app has nothing to get wrong, an agent's draft
  can't carry markup, and the text part always says the same.
- **A draft is its last writer's** (`createdBy` changes with every save, `drafts.ts`, `changed`), so an agent can't put
  other words under what a person has begun to change. **A send names the version the person saw** (`SendInput.version`,
  checked under the lock in `sendDraft`), so nothing that came after it goes out, whoever wrote it. Without a version it
  sends what there is, for a caller that doesn't show it to anyone. **A save names it too** (`DraftInput.version`), so
  an app that slept doesn't put its older words over newer ones.
- **A draft that was sent and is gone is `conflict` for a person, not `not_found`** (`wasSent`, for as long as
  `pruneSentIds` keeps the key): an app that never heard how its send went took "No such draft" for one deleted
  elsewhere and sent the mail again as a new one, without its files. An agent still gets `not_found`: that a person sent
  it is nothing it could see before.
- **A forwarded mail's files stay in the mailbox** until the send. They have no rows of their own: they are the stored
  mail's attachments less `dropped_files`, so opening a forward costs nothing and the store holds only what the person
  added.
- **A new mail's draft may move to another inbox** (the composer's "From"), its files with it: `draft.removed` for the old
  inbox and `draft.changed` for the new one, since a client may see only one of them.
- **A Gmail inbox takes no address typed here:** Gmail puts the account's own address on mail from any it hasn't confirmed,
  so the person would see one sender and the reader another. IMAP servers decide for themselves; a refusal is the draft's
  `error`.
- **A file over the limit is refused by its `Content-Length`** before its body is read. The connection then closes, which a
  client may see as a broken upload rather than the answer, so an interface checks sizes against
  `ServerInfo.sending.maxFilesBytes` first.

## Tests

`test/sending.test.ts` (addresses, names, signatures, what goes out), `sending-queue.test.ts` (undo, later, late,
paused, stopped, restarts, only the version the person saw, a save over an older one, what a sent draft answers once it
is gone), `sending-files.test.ts` (files, forwards, limits, the
routes; whose a draft is after a file) and `cloudflare/sending.test.ts` (a held send across the object's alarm; the
smaller limit). `src/testing/memory-provider.ts` can hold a send (`sendGate`), send as something else than asked
(`sendAs`) and refuse an address (`failSendAs`).
