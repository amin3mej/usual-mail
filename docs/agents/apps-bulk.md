# Apps: many mails at once (`Picks/`, `Senders/`, `Pieces/SectionTitle.swift`, `Reading/UndoStrip.swift`)

Picking several mails, archiving a whole section, and one page for everything a sender sent (0.4.0). What the server
does is in [the contract](../contract-senders.md) and [server-bulk.md](server-bulk.md); the data layer in
[apps-kit.md](apps-kit.md) ("Many mails at once").

## What a person sees

**Picking mails**

| On the Mac | On the iPhone |
| --- | --- |
| A click on the sender's picture picks the row, as ⌘ and a click anywhere on it does | A tap on the picture |
| ⇧ and a click: every row up to it | Press the picture and drag: every row the finger passes; the list scrolls on at its top and foot |
| X, ⇧↓ and ⇧↑, ⌘A ([apps-keys.md](apps-keys.md)) | |
| A plain click still opens the mail | While any is picked, a tap anywhere on a row picks |

- **While any is picked,** the row of tabs gives way to "14 selected" (x or Esc lets them go), "Select all", and mark as
  read, trash, archive and a menu with the rest. The letters are about the picked mails too, and dragging one of them to
  the rail carries them all. Swipes rest.
- **Mails who wait in Screening** are let in or blocked instead, once for each sender.
- **Mails are picked, not places.** A row that moves stays picked, one that goes is let go, and mail that joins a picked
  group later isn't acted on. Another list, a mail opened, or doing something ends it.
- It works on every list of mail, search's results and a sender's page too; not in the Feed, nor on drafts.

**A whole section:** on the Mac "Archive all" at the right end of a section's title on Home, Updates and Receipts, and
in the Feed at the line above the posts already seen. The title's menu has "Select all 14" and "Mark all as read" too.
A section of one mail has none of it. The iPhone shows no "Archive all" since 2026-12-28 (the owner: "remove the archive
all button in mobile"; `ArchiveAll.shows`); a long press on a section's title still has it. The Feed there has none.

**The undo strip** says how many: "Archived 14 mails.", with Undo for ten seconds (six for one mail). What didn't happen
is said over it, with the reason: "Couldn't archive the mail. The mailbox said: …". Before 0.4.0 the mail came back
without a word.

**A sender's page:** "All mail from GitHub" in a row's menu, in the open mail's menu and at the end of its details. On
top who they are, "128 mails since 12 Mar 2024 · 12 not archived · 3 unread", whether they are blocked or not let in
yet, and what can be done to all of it: archive, mark as read, move to Trash, let in or block, unsubscribe, their
alerts. Trash and Unsubscribe ask first. Under it every mail of theirs the server has, newest first, the archived ones
dimmed, and "This is what your server has. Older mail may still be in the mailbox."

On a server before 0.4.0 there is no sender's page. The rest works there.

## How it holds together

- **`ListPicks`**, one to a window, knows the list's rows (`listRows`, as `ListCursor` does) and which are picked. One
  go at picking is a `Stroke`: where it began, where it is, what was picked before it; so a stretch can shrink again.
  `PicksInWindow` puts it in the environment and ends it when `Navigation` changes.
- **`PickedMails`** says what the picked mails can take together: the way back ("Unpin") only when it is every one's,
  and only the mails an action would change (`targets`).
- **A row's press is a stored `PressesRow`**, called as `press { open() }`. `pickMark` lays the tick over the picture
  and `pickAction` is the same for VoiceOver.
- **On the iPhone** each row says where it is (`placedForPicking`), and `picksByDragging`, on the lazy stack, has the
  press. `PickDrag` holds its rules, without a view.
- **A section stands for its rows** (`SectionMails`, `TitledRows.section`), so a group's row brings all its mails.
- **The page is another cover over a stack,** as search is: `Navigation.sender`, `isCovered`. A mail read from it
  belongs to it, and back goes one step at a time. `KeptSenderPage` keeps the loaded page meanwhile.
- **`SenderPage` is the Kit's.** A row there may be a mail no list has, so the list tells the keys and the picks what
  each row is (`listRows(mail:)`).
- **`-UsualMailSender inb_northwind/issue@weeklybuild.example`** opens a page at launch, `-UsualMailKeys "j x sdown
  all"` picks (debug builds).

## Gotchas

- **A button has the finger from its first touch,** so a press recognised by its parent never begins. The picture is a
  tap on the iPhone, a button only on the Mac.
- **A row must be one view, whatever its state.** `if picks == nil { row } else { row.modifier(…) }` makes a lazy list
  lose its place (`scrollPosition(id:)`) when coming back.
- **A lazy stack brings a row back as it was** after an undo: `onAppear` runs again, `onGeometryChange` doesn't. The
  place is kept in the row's own state and told again as it appears (`PlacedRow`).
- **`.opacity` on views that overlap shows the one beneath.** A dimmed picture let the initials under it through, in
  0.3.0 too. `.compositingGroup()` before it.
- **A question on the iPhone is a popover from the view it is attached to,** without a Cancel button: each offer asks
  from its own button.
- **A frame with a least height or width hides its content's own least size,** and a line in it can then be cut. The
  strip and the pills have none.
- **A window that isn't key takes no first click,** in tests: `ClickedWindow`.

## Tests

- **Without a window:** `ListPicksTests`, `PickedMailsTests`, `PickPressTests`, `KeyHandPicksTests`, `StripWordsTests`,
  `SenderWordsTests`, `SenderPlaceTests`.
- **In hosted windows far off screen:** `PickPressTests` (clicks with keys held), `ArchiveAllTests`,
  `UndoStripHostedTests`, `SenderPageViewTests`, `SenderPageLoadingTests` (more of a long list as its end comes near,
  one thing at a time), `ChosenGroundTests` and `HomeItemTests` (by their pixels), `TrackpadHostedTests` (no swipe while
  rows are picked), and `KeyedWindowTests` and `KeptPlaceTests` with rows picked.
- **On the screen,** so only with `USUAL_MAIL_ONSCREEN_TESTS=1`: throwing away all of a sender's mail asks first.
- **In the Kit:** `ManyAtOnceTests`, `UndoBatchTests`, `EventRunTests`, `SenderMailTests`, `SenderPageTests`.
- **Press and drag itself** is UIKit's and was tried in the Simulator only; its rules (`PickDrag`) are tested.

## Checked (2026-12-24)

- **Rules broken one at a time,** 167 of the screens' and 92 of the Kit's. The tests notice all but two, which none can
  tell apart: "Archive all" also keeps the keyboard's focus off itself while it is hidden, and an action on all of a
  sender's mail passes over one that has just gone to the trash while a list still shows it.
- **On the iPhone 18 Pro's Simulator** (iOS 27.0), against the demo server: rows picked by press and drag, archived,
  taken back and picked again; four archived of which one mailbox refused its own, both said; a section's menu; "Archive
  all" in the Feed; a sender's page with its question, and back by a swipe.
- **On the Mac,** a preview copy against the same server, by launch options and `-UsualMailKeys`: four picked and
  archived, one refused; a newsletter's page of 91 mails; a page in the smallest window.
- **Measured** in a debug build with 3,000 extra mails, 1,500 of one sender: archiving all 1,500 shows in 0.22 s, their
  events take 0.15 s together, and undoing 0.56 s. Home's 1,504 mails take 1.2 s.
- **Not checked:** a hand on a real Mac or iPhone, VoiceOver, and a real mailbox.
