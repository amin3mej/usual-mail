# Writing and sending mail

Part of [the contract](contract.md). The types are in `core/src/sending.ts`. Sending as it is here since 0.4.0; a
server before it (no `ServerInfo.sending`) sends plain text at once from the inbox's own address, and an app then offers
no writing.

## Drafts

- Anyone with access to an inbox may write drafts in it. **A draft is whoever changed it last's** (`createdBy`): a
  person may change or delete any; an agent only one that an agent wrote and no person has changed since (`needs_person`
  otherwise), and none that is `queued` (`conflict`).
- **Only a person may send,** or take a send back. A refused send isn't an error response: the call returns the draft in
  state `failed`, with `error`.
- **States:** `draft`; `queued` (sent by the person, held until `sendAt`); `sending`; then `sent` or `failed`.
  `listDrafts` lists `draft`, `queued` and `failed`; `thread(id)` adds those of its thread, one being sent included.
- An answer the server's AI writes when a person asks for it isn't a draft until the person keeps it
  ([drafted answers](contract-drafting.md)).
- `body` holds the person's own words, plain text. The server adds the signature, and the quoted or forwarded mail, as it
  sends, so a draft never carries a copy of them.
- **Changing a draft** replaces its recipients, subject and body; `from`, `quote` and `forwardOf` left out stay as they
  were, and its files stay. A `queued` draft is taken back first: changing one is `conflict`. A new mail's draft may
  move to another inbox, its files with it (`draft.removed` for the old inbox, then `draft.changed`); a reply's or a
  forward's can't.
- **A draft left `sending` by a stop** (the server stopped between starting the send and the provider's answer) becomes
  `failed` at the next start, with an `error` that says the server stopped while sending it, that it may have gone out,
  and to check the Sent folder before sending it again. It can then be changed, deleted or sent again like any failed
  draft.
- If the provider sends it but adds a note, for example that no copy was saved to Sent, the draft is `sent` with `note`.
  **A sent draft with a note is kept for a day** from its `updatedAt` (when it was sent), so the note can be shown:
  `thread(id)` includes it in `drafts`, and `draft.changed` carries it. Then it is deleted with `draft.removed`.
- **A sent draft without a note isn't kept:** `draft.changed` carries it as `sent`, then `draft.removed` follows.
- A sent reply appears in its thread at the next sync, which the server asks for at once.

## Taking a send back, and sending later

- `POST /v1/drafts/:id/send` sends at once without a body. With `undoSeconds` (1 to 120) or `at` (now to 366 days ahead;
  a time already past sends now) the draft is `queued` and `sendAt` says when it goes out. The server holds it, so it
  goes out with every app closed. Both together are `invalid`.
- The apps send with `undoSeconds: 10` (`UNDO_SEND_SECONDS`) and show "Undo" for as long.
- **What goes out is what the person saw.** `version` names the draft as it stood on their screen; one changed since,
  words, people or files, isn't sent (`conflict`). The apps always say it. A draft open in an app shows what an agent or
  another device changes in it as it comes, unless something typed there isn't saved yet, which is then saved over that.
  The app says so when it was an agent, and takes no Send for two seconds after such a change: a press that close was
  about the words before.
- `POST /v1/drafts/:id/unsend` takes a queued draft back: it is a `draft` again, unchanged. Once it is `sending`, `failed`
  or `sent` it is `conflict`; once a sent draft is gone, `not_found`.
- Deleting a queued draft cancels its send.
- **A send that comes due while the server is off** goes out at the next start, unless that is more than a day late
  (`SEND_LATE_MS`): then it is `failed` and says when it was meant to go. One that comes due while its inbox is paused is
  `failed` and says that. Neither is tried again by itself.

## Who a mail is from

- `Inbox.sending.addresses` are the addresses an inbox may send from: its own first (`source: "inbox"`), then the ones
  the mailbox knows (`mailbox`: Gmail's "Send mail as", only those confirmed there) or, on IMAP, those the person added
  (`person`; at most 20). An Outlook inbox sends from its own address alone. A draft's `from` is one of them, `invalid`
  otherwise. An address taken away while a draft names it: sending that draft is `invalid` until it is given another.
- **A new draft without `from`:** a reply goes out from the address the answered mail came to (the first of its To, then
  its Cc, that is one of the inbox's addresses), so an answer never comes from another company or alias; anything else
  from the inbox's own address.
- **The name people see** beside the inbox's own address: the one the person chose for the inbox (`sending.name`); else
  the one the mailbox has for it; else the one on the newest mail sent from it; else the inbox's name in Usual Mail.
  Beside another address: its own name (Gmail's, or the one the person gave it), else the same as the own address's.
- The server asks Gmail for its addresses after a good sync, at most every six hours; an app shows what it last knew.
- **The signature** is the inbox's (`sending.signature`, plain text, at most 2,000 characters, none by default), added
  under the person's words and above a quoted or forwarded mail, after a line of two dashes and a space.

## What goes out

- Every mail goes out as plain text and as the same in HTML, side by side. The HTML is the server's own making from the
  person's plain words (paragraphs, line breaks, web and mail addresses as links), nothing else.
- **A reply** (`threadId` and `inReplyToMessageId`) carries In-Reply-To and References and stays in its conversation. With
  `quote`, the answered mail follows under a line saying when and who wrote it: in the text with `>` before each line, in
  the HTML as it was, its trackers taken out ([pictures](contract-pictures.md)) and its inline pictures left out. A
  mail whose HTML is too large to show is quoted as text.
- **A forward** (`forwardOf`) starts a conversation of its own, so an answer to it never lands in the first one. The
  person's words come first, then "Forwarded message" with its From, Date, Subject, To and Cc, then the mail as text and
  as HTML, trackers taken out, pictures inside it included. Its files come along: they are listed in the draft's `files`
  with `forwarded: true`, may be taken off, and are read from the mailbox when the draft is sent. If one can't be read,
  nothing is sent and the draft is `failed`.
- **The words of a quoted or forwarded mail are its own**, never cleaned or shortened: as text, its text part as it
  came, with its links whole and its indentation and columns kept. Where it has none, or only a stub ("view this
  online") or the HTML's words without their links, the text is made from its HTML, each link's address after its words
  (`the plan <https://docs.example/d/1>`).
- A quoted or forwarded mail's date is written in the time zone the app named (`SendInput.tz`), else the server's.
- **Files** go as real attachments (`Content-Disposition: attachment`), never inline, so every mail program shows them as
  files.

## Files

- `POST /v1/drafts/:id/files?name=<name>`: the body is the file, its type in `Content-Type`. It answers the draft.
  `DELETE /v1/drafts/:id/files/:fileId` takes one off; `GET` answers its bytes, with the safe headers of any
  attachment.
- Together the files of a draft weigh at most `ServerInfo.sending.maxFilesBytes` (25 MB on Node; 10 MB on Cloudflare,
  whose memory is smaller), the forwarded mail's included, and are at most 50. Over it, `invalid` with words a person can
  read. The mailbox may take less: its refusal is the draft's `error`.
- They are kept in the server's store until the draft is sent or deleted.

## Once it is sent

- Everyone it went to is let in, and their screened threads go where they belong.
- **A reply to a thread on the "To reply" stack** marks that thread done, as the person (recorded; it can be undone): it was
  there to be answered. Any other thread stays where it is.
- The server remembers what it sent, so a copy that comes back without the mailbox's own evidence (a mail to oneself on
  IMAP) is still the inbox's own ([sync](contract-sync.md)).

## Who to write to

- `GET /v1/people?q=` answers people from the mail the server holds, for suggestions while typing: whoever has a word of
  their name, or their address, starting with what was typed. Those the inbox has written to come first, then those who
  wrote to it; the newest first. With `inboxId`, the inbox the mail goes out from, its people come before the other
  inboxes'. Never a blocked sender, one still in Screening, or an address nobody can answer (`noreply@` and the like).
  A person's devices only.
