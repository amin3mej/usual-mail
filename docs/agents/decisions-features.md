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

## A mail's files (2026-12-23)

- **Files are over the words, not under them**, where a long mail hides them.
- **One press saves on the Mac, to Downloads**, without a panel: "every file takes four clicks" is what people complain
  about. "Save As…" is in the menu.
- **Web pages aren't previewed on the Mac.** The app takes trackers out of mail, and a preview that loads a page's pictures
  would undo that ([apps-files.md](apps-files.md) has the evidence). Cleaning the page first was weighed: a policy written
  into a copy stops pictures, not every way a page can call home.
- **Kept files are read-only and what leaves is a copy**, so nobody edits a file that disappears.

## Alerts (2026-12-23)

- **Out of the box only people and codes alert.** The most common complaint is a missing or late alert, the next one is too
  many. Whoever wants more turns it on per inbox, or for one sender.
- **The server decides, once per message**, so the Mac and the phone tell of the same mail, and it waits for the AI at most
  45 seconds: long enough to keep a newsletter quiet and to say in a line what a mail wants, short enough for a code (which
  plain rules find when the AI is slow).
- **The iPhone's alerts pass a relay of ours, which can't read them.** Apple takes pushes only from the app's maker, so a
  self-hosted server can't send its own. The server seals each alert with a key only the phone has. Weighed and dropped: a
  push that says only "New mail" and lets the phone fetch the words (iOS gives no promise it will run, and a server at home
  may not be reachable from outside), and a third party's push service (it would read the mail).
- **The relay keeps nothing** ([relay.md](relay.md)): a table of phones would be a list of who uses Usual Mail.
- **The relay's address is a build setting**, not the server's: Apple's key works for one team's app, so whoever builds the
  app is who can run its relay.
- **The code is in the alert** (the owner's order), and never a sign-in link, which the pill doesn't show either.
- **Hours are each inbox's**, in the time zone they were set in: a company's mail may be quiet in the evening while a
  private inbox isn't. A code and a sender chosen for "Always" ignore them.
- **What comes outside the hours is not told later.** It is in Home, unread; a pile of old alerts in the morning is what
  people turn alerts off for.
- **The Mac app stays open without its window,** as mail apps do, and offers to open at login. It doesn't turn that on by
  itself.
- **"Copy Code" opens the iPhone app**, since iOS lets an app write to the pasteboard only in front.
- **No count on the icon.** Home's unread count is already there when the app opens, and a red number is what several people
  asked to be rid of.
