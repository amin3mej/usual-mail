# Apps: a month's receipts and invoices (`Papers/`)

One inbox's receipts and invoices of a month, saved as one folder with a list of the amounts (0.4.0). Which mails those
are and what the server knows of each: [the contract](../contract-papers.md) and [server-papers.md](server-papers.md).

## What a person sees

**"Save a month's receipts…"** is at the top of Receipts, and in the Mac's File menu. It opens a sheet for the inbox
showing, or for the first one. On a server before 0.4.0 neither is there.

**The sheet** has the inbox (when there is more than one), the month, and each of its receipts and invoices: who it is
from and how much, the day, what for, and what it brought. Until the 15th it opens on the month before, then on the
month itself.

**What may be missing** stands under the month: mail waiting in Screening, mail nobody has sorted, and the day the
server's mail begins.

**The folder,** "Harbor & Pine, November 2026", holds:

- each file a mail brought, as "2026-11-15 Kestrel Roasters, Invoice-2026-118.pdf", so that by name they are in order;
- each mail that brought none, as a PDF on A4 with its subject, who it is from, to whom and when at the top, its links
  working;
- "Harbor & Pine, November 2026.csv", with a line for each mail: date, type, sender, what for, amount, currency, whether
  it was paid, when it is due, and what its files are called.

**On the Mac** it goes to Downloads, with "Show in Finder". **On the iPhone** "Save to Files…" asks where, and "Share…"
hands it on packed as a zip.

**When something doesn't come,** nothing has left the app. The sheet says what and why. "Try again" asks for that alone;
"Save without it" goes on, and the list says "(not saved)" there.

## Where it is

| File | Holds |
|---|---|
| Kit: `Models/Papers.swift`, `Models/Month.swift` | Core's shapes; a month as it begins and ends where the person is |
| Kit: `Store/MonthPapers.swift` | One inbox's papers of a month, every page of them; which months to offer; `MailStore.hasPapers` |
| Kit: `Store/PaperFolder.swift` | A folder on its way out: each name and each content once, moved or packed |
| Kit: `Sample/SamplePapers.swift` | The tour's answer |
| UI: `PapersSaving.swift` | Fetching, what didn't come, handing the folder on |
| UI: `MailPrinter.swift`, `PaperPage.swift` | A mail as a PDF, under its head; a page of the web cut into sheets |
| UI: `PapersList.swift` | The list of the amounts |
| UI: `PapersSheet.swift`, `PapersOpening.swift`, `PapersWords.swift` | The sheet, what opens it, its words |

`-UsualMailPapers inb_harbor/2026-11` opens the sheet at launch (debug builds).

## How it holds together

- **Files come through the app's own store of them** (`MailFiles`), three at a time. One opened before isn't fetched
  again.
- **The folder is put together only when everything is here,** in a place of the app's own, and leaves in one move.
- **The same content is there once,** whatever its name: an invoice that came again with its reminder would be booked
  twice. Both lines of the list name the one file.
- **Another inbox or month, or the sheet closed, calls the saving off.** What had come is kept for the next try.
- **A mail is printed by a web view nobody sees,** under the walls it has on its page: none of its scripts run, and its
  pictures come only through the server. It waits 20 seconds for them, but never prints before all its words are there.
- **Who it is from stands on a page of its own** (subject, From, To, Date), and the two are put together on the paper.
  Over the mail in the same page, a mail's styles could cover it with another sender and another day.
- **A page ends between lines.** A script measures lines, pictures and table rows in the laid out mail and says where. A
  row taller than a fifth of a page may be cut, between its lines: many mails are laid out as one tall row.
- **A mail wider than the paper** is laid out wider and drawn smaller, down to half. What is wider still is cut off.
- **The list** has a decimal comma and semicolons where the device's region writes numbers so, or a spreadsheet there
  would read one column of text. A cell that a sender or the AI wrote never starts a formula. A refund is under zero.
- **A visitor on the sample** sees the sheet and is told that there is no server to save from.

## Gotchas

Of WebKit and PDFs (macOS 27, iOS 27.0):

- **A PDF of a part of a page** leaves out the words outside it, but a background that crosses it is drawn whole, and
  `drawPDFPage` doesn't stop at the page's box: clip to it, or the mail's ground runs over the margins.
- **Links stand beside a page's drawing** (`PDFPage.annotations`), and `drawPDFPage` leaves them out. They are set again
  with `setURL(_:for:)`, whose place isn't moved or scaled with the drawing.
- **Under CSS `zoom` the places WebKit gives for lines are wrong.** So a wide mail's page is made wider instead.

Of the sheet:

- **A sheet that a window's own modifiers open** knows the window's size only when `\.windowSize` is set outside them
  (`MailWindow`). It was zero there, and a sheet could be taller than its window.
- **A count inside an animation crossfades at each number.** The sheet animates by `PapersSaving.step`, which is the
  same however many have come.

## Known corners

- **An invoice behind a link** ("Download your invoice") isn't fetched. The mail is saved, and the link works in it.
- **An amount that is only in a file** is missing in the list: nothing reads files.
- **A mail longer than 200 pages** ends there.
- **Older mail that is only in the mailbox** isn't in the folder. The sheet says from which day on it has any.

## Tests

- **The Kit:** `PapersModelTests`, `MonthPapersTests` and `PaperFolderTests`, all in `PapersTests.swift`.
- **The screens:** `PapersWordsTests` (the list too), `PapersSavingTests`, `PapersSheetTests`, and `MailPrinterTests`,
  which has real web views lay mails out and reads the PDFs. `PRINTED_MAILS=<folder>` keeps those.
- `PapersBench` is a stand-in for a server that gives files one at a time, late or not at all, with a Downloads folder
  of its own. No test saves into the real one.
- `PresentedSizeTests`, `KeyHandTests` and `LaunchOptionsTests` have a case each.

## Checked (2026-12-25)

- **Rules broken one at a time,** in copies of the packages: 41 of the server's, 51 of the Kit's and 118 of the
  screens'. A test noticed each, nine of the screens' only once it had another case.
- **iPhone 18 Pro (iOS 27.0, Simulator), against a demo server** whose Harbor & Pine had a full month: sixteen receipts
  and invoices; "Fetching 3 of 17…"; a file that came only at the third try, with "Try again"; seventeen PDFs and the
  list in Files; the same as a zip through "Share…"; a receipt of 90 rows on four pages, no row cut, its link working;
  the sheet at four sizes of text.
- **The Mac's sandboxed debug copy, against the same:** the folder in Downloads with "Show in Finder", saved by a
  temporary line of code instead of a click. The sheet at the largest text, over the smallest window too.
- **Not tried:** pressing the Mac's button or menu item by hand in the running app (tests press them in a window off the
  screen), a real iPhone, the list in Numbers or Excel, the tour's sample in the running apps, VoiceOver.
