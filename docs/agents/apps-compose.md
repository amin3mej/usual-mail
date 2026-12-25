# Apps: writing mail (`UsualMailUI/Compose`, `UsualMailKit/Compose`)

Reply, reply all, forward and new mail on the Mac and the iPhone, files, sending as another address, a signature per
inbox, sending later and ten seconds to take a send back (0.4.0). What the server does is in [the contract's sending
page](../contract-sending.md) and [server-sending.md](server-sending.md). The AI's part (Draft, and answering one by
one) is in [apps-drafting.md](apps-drafting.md).

## What a person sees

- **Write** (`WriteButton`, ⌘N): at the top of the Mac window's right column, and beside search in the iPhone's top row
  over the lists (`Navigation.showsList`; the owner's words of 2026-12-24, "move the (write new email) button to top
  next to search button"; until then in the card's bottom corner). From "All inboxes" the composer asks "Who is this
  from?" first, so a mail never goes out from whichever inbox is first.
- **Answers** (`Answer`): Reply, Reply all (only where it reaches more people than Reply) and Forward at the foot of an
  open mail, in More, in the Mac's Message menu (⌘R, ⇧⌘R, ⇧⌘F) and first in the Mac's bar. The iPhone's row has room for
  its five buttons only (six need 372 points, a 402-wide phone has 370), so Reply is in the card's bottom corner while a
  mail is open; holding it offers the others. None for a sender who still waits in Screening.
- **The composer** (`ComposeView`): the company on a band in its colour with its icon, name and address on top. An
  answer is locked to the address its mail came to; a new mail's is a menu of every inbox and address. On the Mac it is a
  window of its own per mail, beside the mail being answered; on the iPhone a sheet.
- **People** (`PeopleField`): chips, with people from the server's mail suggested under the line. Return or Tab takes
  the marked one, the arrows mark another, and nobody is offered who doesn't fit what is typed at that moment; an
  address typed whole goes in as it is, or as the one person who has it. The lines never give way when the keyboard
  leaves little room; the words, the files and the answered mail under them do. On the iPhone everyone folds to one line
  while the words are written (`FoldedPeople`).
- **Files** (`ComposeFiles`): picked, dropped or, on the iPhone, from the photo library as JPEG. Real attachments, never
  inline.
- **After Send** (`SendStrip`): "Sending to Maya Kim…" with Undo for ten seconds, which opens the mail again as it was;
  then "Sent."; a planned mail says when; one that failed says why and stays until it is opened or put away, whichever
  device sent it.
- **Drafts** (`DraftsView`, a place in the rail and the iPhone's second set of tabs): what didn't go out, what goes out
  later, what isn't finished, over all inboxes. Under an open mail its own drafts (`ThreadDrafts`), an agent's with "Read
  and send".
- **Settings › Accounts › "Name, signature and addresses…"** (`SendingSheet`, `SendingForm`): per inbox. Gmail's other
  addresses are listed only: Gmail keeps them.

## How it holds together

- `ComposeModel` is a mail being written, apart from any window. It saves itself to the server a second after each
  change (so every device has it) and carries `threadId` and `inReplyToMessageId` on every save, as the server takes a
  draft whole.
- **What goes out is what stands on the screen** (`ComposeModel+Following`). An open mail follows its draft: an event,
  or a refresh that brings a newer version, shows it where nothing typed here is unsaved; what is unsaved stays and is
  saved over it. An agent's change is said on the red line ("Claude Code just changed this draft. Read it again before
  you send it."), and Send does nothing for two seconds after any change, as a press that soon was about the words
  before. Every send names the version (`SendInput.version`). A `conflict` is looked up rather than taken for "sent
  already": changed since, it shows and says so, or goes out at once when it still says the same; still a draft of this
  version, the server's own words stay (a pause this device hadn't heard of). A draft deleted elsewhere is sent only
  when Send is pressed once more, as a new one, and not without its files.
- **A press on Send is about the mail that stands there** (`comesTooSoon`): one that has just come up in "Answer one by
  one", or an answer the AI has just written, takes none for a second, and none from a key held down since before. An
  answer without words or files can't be sent at all; a new mail and a forward can.
- `ComposeDesk` keeps a model whose window closed before the server had its words, and opens it again. Quitting the Mac
  app waits up to six seconds for saves (`MacDelegate`); the iPhone saves on its way to the background.
- `OutgoingMail` follows a send by the server's events, and by a refresh when they were missed.
- `EnvironmentValues.compose` is nil on a server older than 0.4.0, whose inboxes don't say how they send
  (`MailStore.canWrite`), and nothing offers to write. In the sample the composer opens; Send says there is no server.
- `-UsualMailCompose new|reply|replyAll|forward|draft:<id>|all` opens it at launch, to look at without clicking.

## Gotchas

- **An alignment guide inside an `if` in an overlay is ignored** (SwiftUI, seen on macOS 27 and iOS 27.1): the
  suggestions lay over the line being typed in. The guide goes on a stack around the `if`;
  `ComposeFieldsHostedTests` measures it.
- **A frame with only a `minHeight` shrinks below its content** when its stack is short of room, and what is in it
  spills out both ways: the chips slid under the band. Lines that must keep their height are `fixedSize` vertically.
- **A text field writes its text to its binding once more as Return is pressed,** unchanged. What a change resets (the
  arrows' mark) has to look whether it is one.
- SwiftUI reads a field's keys from `NSApp.currentEvent`: a test that hands a window an arrow key has to say it is the
  current event (`ClickedWindow.strike`), or `onKeyPress` isn't called.
- `onKeyPress` hears hardware keyboards only: on the iPhone a chip goes by its x, not by Backspace.

## Checked

Kit 719 tests and UI 693 on 2026-12-23. Seen on the Mac (preview copy) and on an iPhone simulator (iPhone Duo, iOS 27.1)
against the demo server: a new mail with its company asked for, suggestions, two photos attached, Send, Undo with
everything back, a planned mail, Drafts, a failed mail with its reason, a reply left half-written and found again under
its mail, the signature saved. Not seen: a real mailbox, and dropping files.
