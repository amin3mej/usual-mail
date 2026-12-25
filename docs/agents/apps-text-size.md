# Apps: the size of the text (`Theme/TextSize.swift`, `Theme/TextSizeSetting.swift`)

The text follows the size a person sets (0.4.0): the system's on the iPhone, the app's own on the Mac. Before, it was 10
and 12 points everywhere, whatever anybody had set.

## What a person sees

- **On the iPhone** everything written grows with Settings › Display & Brightness › Text Size, and with the larger sizes
  under Accessibility. Settings › Appearance says where to find them.
- **On the Mac** ⌘+ and ⌘− change it in any window, ⌘0 sets it back. The View menu has the three, and Settings ›
  Appearance a slider. Seven steps, 100 % to 235 %. macOS has no such setting that apps could follow.
- **Mails grow too.** On the Mac a mail's page is zoomed as in a browser, pictures and all, and the card is as much
  wider, as far as the window has room. On the iPhone, where the card can't widen, only the text grows.
- **Icons and sender pictures** beside text grow with it.
- **Bars, the rail and buttons in rows stop at 135 %,** as iOS's own bars do. On the iPhone, holding a finger on a bar's
  button shows it large in the middle of the screen.
- **What stood beside each other stands under each other** where the text is twice as large and the window not wider: a
  row's title, its time and its line, a sheet's field and its name.
- **At the standard size the apps look as before.**

## How it holds together

- **One measure, the environment's `dynamicTypeSize`.** On the iPhone the system sets it. On the Mac `appTextSize()`
  does, at the root of each window, from `UsualMailTextSize` (a step, 0 to 6).
- **Every size in a view is the design's.** `.sans(12)`, `.systemFace(13)` and `.wordmark(…)` grow it by
  `TextSize.growth`, which is how iOS's body text grows, for every size alike, and never below the design's. Lengths
  that belong to text are `@Grown` or `.grownFrame(…)`. Margins inside a box with text grow; the page's margins,
  hairlines and the smallest window don't.
- **`barTextSize()`** stops the growth at 135 % (`xxxLarge`).
- **`stacksLines`** says that a line can't hold what the design puts on it: an accessibility size in a window not wider
  in proportion. `LineOrStack` with `LineSpacer` and `LineDot` follows it, `lines(_:)` allows two more lines there, and
  `wholeLine()` is for words that are never cut (a button's name, a row's time).
- **Sheets and popovers on the Mac begin again at the standard size,** whatever their window has. So what they hold says
  `presentedTextSize()`, which `inSettingsSheet` and `popoverMenu()` do for theirs. `PresentedSizeTests` reads the
  sources and fails for one that doesn't.
- **The Mac's own controls ignore the text size.** `Settings/SystemControls.swift` has them: `borderedButton()`,
  `MenuPicker`, `rowSwitch()` and `DateField`, each the system's own at the standard size. A segmented picker's words
  and the calendar's never grow, so from 135 % on Settings' usage has a menu for its period, and "Send later" a date
  field.
- **The slider is taken when it is let go,** or it would move under the pointer. A step by an arrow key, by VoiceOver or
  by one of its two letters has nothing to let go of and is taken at once.
- **Room for it:** `SheetWidth` (as wide as a grouped form fills, 744, and as the window allows), `MailLayout`'s
  `growth` (the card), `grownDefaultSize` (the composer's and the answers' windows), `RailFit.openWidth(at:)`,
  `GuideLayout` (the Google set-up), `PairingLayout.covers` (the wordmark leaves where a card would lie over it).
- **`HTMLMailView`** zooms with `WKWebView.pageZoom` on the Mac. The page answers in its own pixels, so its height is
  multiplied, and its width compared with what the view holds of them. On the iPhone `HTMLMail.textStyle` sets WebKit's
  `-webkit-text-size-adjust`, which the Mac's WebKit doesn't know.
- **`MenuRefresh`** brings the menus up to date before each key pressed with ⌘. SwiftUI does it only as a menu opens:
  after ⌘+ the items for ⌘− and ⌘0 would have stayed greyed out, as ⌘N was in an app just opened.
- **`-UsualMailTextSize 0`** to `6` opens the Mac app at a step.

## Writing a view

- Text: `.sans(…)`, never `.font(…)`. An icon: `Icon.view(size:)`. A frame around text: `.grownFrame`.
- Two things on a line: `LineOrStack`. Which of them gives way: `.layoutPriority(1)` on the one that shows as much as it
  can, `.wholeLine()` on the one that is never cut.
- A row's menu: `.rowContextMenu`, which gives a held row on the iPhone a ground of its own.
- A sheet or popover: `.presentedTextSize()` on what it holds, `.sheetWidth(…)` for its width, and `.sheetHeight(…)` for
  one that is as tall whatever it holds.
- Look at it in the smallest window at 235 %, and on the iPhone at the largest of all sizes (AX5).

## Gotchas

Of layouts:

- **`AnyLayout` in a lazy list's section header** keeps `scrollPosition(id:)` from bringing the list back to its place.
  `LineOrStack` is two plain stacks in an `if`.
- **An `HStack` whose children can both grow** halves the line, and a `Text` in one wraps rather than insist on its
  width.
- **A `Grid` in a form's row** gets the height of its words on one line, so what wraps is cut off, and shares its room
  out evenly. Settings' usage chooses between a grid and rows by `ViewThatFits`.
- **On screens with three pixels to a point** a text in nested stacks may be offered a hair less than it measured, and
  drops to its first line. `Text.sans` fixes its height at the accessibility sizes. A `Menu`'s label gets a rounded
  width, so `ViewThatFits` in it dropped a name that fitted (`WholePoints` in `Phone/PhoneTopBar.swift`).
- **`.multilineTextAlignment` on a borderless `Button`** doesn't reach its words on the iPhone. Say it on the label.
- **A frame with only a least height** takes less than its words need where it is offered less, as over a list that
  wants the room: `ButtonPill` fixes its height.
- **A stack without anything in it** still gets its neighbour's spacing: the strip leaves out the row of its buttons
  when it has none.
- **What a window's own modifiers open** sees only what is set outside them. `MailWindow` sets `\.windowSize` there
  again: it was zero in the rule's and the receipts' sheets, which then grew taller than a small window.
- **The iPhone's menu picker** in a form lets a value of two lines run past its row at the largest sizes, so at the
  accessibility sizes `MenuPicker` has a row of its own there too.

Of the Mac's controls (measured on macOS 27):

- **A bordered button** follows a font on its label, not one on the button. **A menu picker** follows the font of each
  choice's own `Text`. **Text fields** follow `.font`. **A checkbox's box** stays.
- **Anything around a grouped `Form` that sets `controlSize`** takes its small switches away: `rowSwitch()` says the
  size.
- **A grouped form** is at most 684 points wide. It lays a larger switch out well, but puts a menu picker's name 5 to 7
  points too high beside a larger menu, so above the standard size `MenuPicker` has a row of its own.
- **A build that wasn't made anew may crash** after a helper that returns `some View` was changed (`EXC_BAD_ACCESS` in
  `initializeWithCopy`): build all of `UsualMailUI` again.

## What stays as it was

Context menus, the menu bar, the system's alerts, file panels and Quick Look on the Mac. The icons to choose from in an
inbox's settings. In the smallest window (820 × 560) at 135 %, Outlook's registration step stands 8 points from the
window's edge rather than 24, and "Copy the prompt" of the Google set-up begins to fade at the foot.

## Tests

In the UI package:

- `TextSizeTests`: growth, whole points, bars, when lines stack, the rail's and the card's widths, the steps, the
  slider, the menus.
- `SystemControlsTests`: each control is the system's own at the standard size, by its pixels, and grows.
- `PresentedSizeTests`: every sheet and popover, a menu taller than its window, "Send later", two sheets in both
  windows.
- `GrownRowsTests` and `NarrowPagesTests`: titles, times, "Archive all", the strip, the sample's marker, and twelve
  pages in 343 points, at the largest size too: nothing past the margins.
- `UsageSectionTests`, `GrownMailTests` (a page measured by WebKit), `OpenRailTests`, and the larger sizes in
  `ConnectStepTests` and `GoogleSetupLayoutTests`.

71 rules were broken one at a time to see that a test fails. One does for all but two, which change nothing a person
sees: `LineOrStack` as one `AnyLayout`, whose slip in the Feed the list's own hold repairs, and the Feed's first hold as
it comes back, which the posts' own reports ask for again.

## Checked (2026-12-25)

With a preview copy of the Mac app and the iPhone app on an iPhone 18 Pro Simulator (iOS 27.0), both paired with a demo
server.

- **The standard size against the version before, pixel by pixel:** 27 pages of the iPhone and 35 of the Mac. What
  differs is meant: names the switcher had lost on "To reply" and "Settings", the new "Text size" section, the day's
  usage after midnight, letters moved by less than a pixel.
- **iPhone:** every page and sheet at AX3; Home, Drafts, Updates, Receipts, the Feed, a reply and the answers written
  one after another at AX5; the Inbox, Search, Home and Drafts at the largest ordinary size (`xxxLarge`); rows held on
  Home, Tasks, Drafts, Inbox, Search and the Feed; a bar's button held.
- **Mac:** every page, sheet, menu and first-run step at 235 %; Settings › Alerts, the Inbox, the Feed's keys and the
  strip at 100, 110 or 135 % as well; Settings › AI in the smallest window.
- **Not tried:** ⌘+ and ⌘− by hand (key events made by the app itself were), dragging a mail with larger text,
  VoiceOver, a real iPhone.
