# Decisions: the features of 0.4.0

The owner asked on 2026-12-23 for twelve features, in order. Each section says what was chosen while building one and
why; what a feature does is in the contract and in the parts' own notes.

## Writing mail (2026-12-23)

- **The server holds every send for ten seconds** (`UNDO_SEND_SECONDS`), not the app: a phone that locks or loses its
  connection in those seconds still sends, and Undo works from any device. A mail planned for later is the same hold,
  only longer, so there is one way a mail goes out ([contract-sending.md](../contract-sending.md)).
- **A mail never goes out from whichever inbox is first.** An answer goes from the address its mail came to and can't be
  changed; a new mail from "All inboxes" asks "Who is this from?" before anything else. The most common complaint of
  people with several companies was the wrong sender, and a menu that is already filled in is not read.
- **The company's colour is on the composer**, as its icon is in the rail: seen before it is read.
- **Files are attached, never inline.** What a person picks arrives as a file on the other side.
- **The iPhone's photos go as JPEG.** HEIC doesn't open everywhere mail is read.
- **Gmail's other addresses are Gmail's.** They are read from Gmail and listed, not edited here: Gmail refuses to send
  from an address it doesn't know. An IMAP mailbox's are typed by the person.
- **Suggestions are the server's, from the mail it holds**, the inbox's own people first, then the other companies'.
  No address book is read or uploaded.
- **On the Mac a composer is a window, on the iPhone a sheet.** The mail being answered stays readable beside it.
- **Write and Reply share the iPhone's bottom corner.** The row under an open mail holds five buttons and has no room
  for a sixth at 44 points.
- **The apps offer nothing to write with against an older server**, rather than failing on Send.
