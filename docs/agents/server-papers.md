# Server: an inbox's receipts and invoices of a month

How the server does what [the contract](../contract-papers.md) says (0.4.0, no migration). What is read of the money is
in [server-ai.md](server-ai.md); the apps' side is [apps-papers.md](apps-papers.md).

`src/service/papers.ts` holds all of it: which threads (`withMailIn`), their mails with their files (`mailsOf`), which
of them are papers and what each says (`papersOf`, `saying`), and what may be missing (`missing`, `heldSince`). Which
attachments are files is `isPaperFile` in `core/src/papers.ts`, so an app's sample can ask the same.

## Choices

- **A mail, not a thread, is a paper.** A supplier who answers in one conversation for a year has twelve invoices in it,
  each of its own month.
- **A thread's details are given to the mail they are about.** The server keeps one amount for a thread, the newest. A
  mail has it only when it says it, by the check the AI's answer passed (`writtenIn`), and only the last one that does
  has the state and the date with it: an October invoice must not show November's due date. What the server no longer
  knows (the amount of the invoice before) is left out, not guessed.
- **Worked out when asked.** No table of papers to keep right; the texts of a thread's mails are read only when it holds
  more than one, one mail at a time, since each may be megabytes.
- **Screened ones are counted, not listed.** The folder goes to somebody who pays or books what is in it.
- **`heldSince` goes by the oldest threads,** twenty at a time until one has mail that came with the sync. The messages'
  mark (`listed`) stands behind their bodies in the row, so no query filters all messages by it.

## Known corners

- **Two bills in one thread, with different amounts:** the earlier one has no amount, only its file and its sender's
  name.
- **What the inbox itself sent is never a paper,** so an invoice the person wrote isn't here; the answer to it is when
  the thread is filed as an invoice.
- **An amount written only in the file** isn't read, by the AI neither.

## Measured (2026-12-25, on the development Mac, the store in memory)

6,000 mails of 28 KB, a third with a file, a quarter filed as receipts: a month with 87 papers in 10 to 15 ms, one with
171 in 20 ms.

## Tests

`papers` and `rest`; in workerd, `cloudflare/papers` (130 invoices at once, and a file of one from the mailbox). The
rules were broken one at a time, 41 of them, and each is noticed.
