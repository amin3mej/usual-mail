# An inbox's receipts and invoices of a month

Part of [the contract](contract.md). The mails of one inbox that are a receipt or an invoice, of a time the person
picks, with what each says of the money and the files it brought (the owner's order of 2026-12-23): so an app can hand
over a company's papers of a month together, instead of somebody hunting through the mail for them. The shapes are in
`core/src/papers.ts`. It is a person's: an agent is answered `needs_person`, and finds receipts with a search.

`ServerInfo.papers: true` says a server has it.

## Asking for them

`papers` (`GET /v1/papers?inboxId=…&after=…&before=…`) answers a `PapersPage`: the papers dated from `after` on and
before `before`. The server knows no months: an app gives the two moments, as the month begins and ends where the person
is. `invalid` when `after` isn't before `before`; `not_found` for an inbox that isn't there.

`limit` and `cursor` count threads, newest first. A thread may have several papers in a month or none, so the papers
aren't in the order of their dates, and a page may be empty and still have a `nextCursor`. All of it is worked out from
the stored mail: nothing is fetched from the mailbox, and no model is asked.

## Which mails

**A thread counts** when it is filed as `receipt` or `invoice`, whoever filed it, done or not. It doesn't when it is in
the trash or gone from the mailbox, nor while its sender waits at Screening.

**Its papers are mails somebody sent the inbox in that time,** as far as a person sees them
([blocked senders](contract.md#blocked-senders)):

- each that brought a file. Every attachment is one but a picture in the mail's text and what mail programs add by
  themselves: a signature, a calendar entry, a contact card, a delivery report (`isPaperFile`);
- the last that says the thread's amount, when none with a file says it;
- with neither, the thread's newest mail, when all of its mail is of that time or it has no file and no amount at all.

A conversation that goes on for months has its papers in each of them, and none in a month that only brought "Thank
you". A paper without `files` is the mail itself: the receipt is in its text.

## What each says of the money

A thread has one `payment`, its newest facts ([payment details](contract-ai.md#payment-details)). Each paper has the part
of it that is about that mail. A mail says an amount when the amount is written in its subject or text, by the check the
AI's answer passed too.

| Paper | `payment` holds |
|---|---|
| The last mail that says the amount | All of it. When that mail isn't a paper, such as a reminder that follows the invoice in the same time, the paper that says it has all of it |
| An earlier one that says the same amount | `party` and `amount`: whether it is still due, and by when, isn't known of it. For a refund, `party` alone: that mail is about the money that was paid |
| Any other | `party` alone. An amount that a later mail replaced isn't kept |
| No amount was read | All of the rest on the last mail that brought a file, or else the newest; `party` on the others |

It is absent until the thread has been read.

A receipt or an invoice is read for this though it is done, for 62 days ([the server's AI](contract-ai.md)); one that is
older and was never read has no `payment`.

## What may be missing

Forgetting a receipt is what people fear most here, so the first page also has `missing`, and an app says it:

| Field | Holds |
|---|---|
| `screened` | Threads of that time filed as a receipt or an invoice whose sender nobody has let in. They aren't listed: a made-up invoice is a common trick |
| `unsorted` | Threads of that time nobody has sorted: the AI isn't set up or hasn't come to them, or they were done before the inbox was connected, and those the AI leaves |
| `heldSince` | When the oldest mail the server took from the mailbox is from; `null` when it has none. Older mail is only in the mailbox ([sync](contract-sync.md#sync)). Mail opened from a search of the mailbox is listed like any other, and doesn't count here |

## Not part of it

- **Totals.** An invoice and the receipt for it are two papers about one payment: a sum would count it twice.
- **Amounts that are only in a file.** The server doesn't read attachments.
- **Fetching the older mail,** and one list for several inboxes: each company has its own books.
