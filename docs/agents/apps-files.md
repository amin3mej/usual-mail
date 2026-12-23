# Apps: a mail's files (`UsualMailUI/Files`, `UsualMailKit/Store/MailFiles.swift`)

Opening, saving and handing on the files that came with mail, on the Mac and the iPhone (0.4.0). The server's part is
`GET /v1/messages/:id/attachments/:attachmentId`, which it fetches from the mailbox each time.

## What a person sees

- **Files at the top of a message** (`MessageFiles`, in `MessageBody`, so in the Feed's posts and the composer's answered
  mail too): each with its name and size. A press previews it with the system's Quick Look.
- **Every file of a conversation in one list** (`ConversationFiles`): "5 files in this conversation" under the summary,
  opened by a press, newest first, each with whose it is and when. Only when an earlier message has files; the newest
  one's are in view anyway. The same file sent again (name, size and type) is there once.
- **Saving:** on the Mac a button beside each file puts it in Downloads and becomes a tick that shows it in the Finder;
  "Save As…" and "Share…" are in its menu; "Save all" for several. On the iPhone, holding a file offers Save to Files and
  Share, and Quick Look has its own share button.
- **Dragging out** (the Mac): the file itself once it is on this Mac, else a promise of it, fetched as it is dropped.
  Resting the pointer on a file for 0.2 s fetches it ahead (up to 25 MB), since many apps take no promises.
- One that can't be fetched says why, in red, under its name.
- Left out (`MailFileList`): pictures the message's HTML shows, and S/MIME and PGP signature parts.

## How it holds together

- `MailFiles` fetches each file once and keeps it in the app's temporary folder, one folder a file, until the app starts
  again or signs out (`AppSession`), which also empties the system's URL cache.
- **Kept files are read-only (0444).** Quick Look offers "Open with Preview"; a change saved there into our temporary
  folder would be lost with it, so that app has to ask where to save. Whatever leaves the folder is a copy (0644).
- `MailFile.safeName`: no path separators, no leading dots, one line, at most 200 bytes with its ending kept, and no
  characters that turn text round (U+202E makes "invoicefdp.exe" out of what reads "invoiceexe.pdf").
- The Mac app's sandbox may write to Downloads and to a place chosen in a panel (`UsualMail-macOS.entitlements`).

## Web pages aren't previewed on the Mac

The Mac's Quick Look loads the pictures and styles a web page names, which tells its sender that it was opened. Found by
previewing files that name a picture on a local listener (macOS 27, 2026-12-23): html, htm, xhtml, svg, web archives, and
a ".doc" or ".xls" that is HTML inside were loaded; docx with an external picture, rtf, eml, mht, vcf, md and xml weren't.
`WebPage` tells by the ending and the first 4 KB, and the file says "A web page, which can tell its sender that it was
opened. Save it to open it in your browser." The iPhone's Quick Look loaded nothing for html, xhtml, svg and an HTML ".doc"
(iOS 27.1), so it previews them.

## Checked

`MailFileTests` and `StoreFileTests` (Kit), `MailFileListTests` and `MailFilesHostedTests` (UI). On the iPhone simulator
against the demo server (2026-12-23): both places, a PDF and four web pages previewed, the share sheet, one file and seven
saved to Files, a paused inbox's words, the same file opened once resumed. On the Mac: the look of both places, and from a
sandboxed tool that the Downloads permission is what lets a file be written there. Not tried: pressing, dragging and the
save panel on the Mac (nothing here can click), and a real mailbox.
