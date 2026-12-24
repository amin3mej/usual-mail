# Apps: rules (`Rules/`, `Settings/RulesTab.swift`)

"Always do this for this sender", and one page of what each inbox has learned (0.4.0). What the server does is in
[the contract](../contract-rules.md) and [server-rules.md](server-rules.md).

## What a person sees

**On any mail,** in its row's menu and in the open mail's menu: "Always do this for this sender…". On a mail a rule
sorted there is "Change this rule…" too, and only that when the rule is the sender's own. A sender's page has "Make a
rule". Mail that waits in Screening offers none.

**The sheet** says whose mail (them, everyone at their domain, the mailing list it came on), each with how much of it is
here already, words the subject must have, and what happens to it:

| | Choices |
| --- | --- |
| Sort as | As usual, or one of the categories "Move to" offers |
| Goes to | As usual, Archive, To reply, Pinned, Trash |
| Add to Tasks | As usual, Always, Never; not for mail that is archived or thrown away |
| Mark as read | |

Then the newest three mails it would sort. At the foot, always in sight: the rule as one sentence ("Mail from Parcelway
(updates@parcelway.example) is archived"), "Also sort the 91 mails already here", off until it is asked for, and Save.

- **The mail it was opened from is sorted at once,** whatever was done with it before; new mail as it comes.
- **The strip says it:** "Rule made, and 91 mails sorted.", with Undo for ten seconds, which takes back the rule and the
  sorting together.
- **One rule for one sender.** A new one starts as the person's own rule for exactly them does, and takes its place.

**Settings, Rules:** a section for each inbox. An agent's suggestions come first ("Use this rule", "Dismiss"), then the
rules in the order the server checks them: the sentence, who made it, how often it was used, and a switch. Pressing one
opens the sheet, with "Remove rule" in it, which asks first since nothing takes it back.

On a server before 0.4.0 the tab lists, switches, changes and removes rules; no mail offers to make one.

## How it holds together

- **`RuleForm`** (the Kit) is the sheet without its views: whose mail, what happens, the sentence, what is here already,
  saving, removing and why either was refused. What a rule does that the form has no choice for, such as letting the
  sender in, stays as it is.
- **`RuleWords`** writes the sentence, which is the rule's `text`, so the dashboard and agents read the same one. The
  text of a rule somebody wrote stays until what it does is changed.
- **`MailStore.keepRule`** makes or changes the rule, removes the person's other rules for exactly the same mail, then
  asks for the sorting. All of it is one step of undo (`RecentAction.rule`): the mail first, then the rules. When only
  the sorting was refused the rule stays, and the strip says so.
- **`RuleAsk`** is what the sheet is opened for; `\.openRule` opens it from any menu and is nil where rules can't be
  made. `RulesInWindow` has the one sheet of a window, and goes back to the list when the mail being read was archived
  by the rule made from it.
- **`RulesInOrder`** puts the copy's rules, oldest first, in the order the server checks them.
- **Seven tabs in Settings.** On the iPhone their row has no room for the chosen one's name, so the page begins with it
  (`SettingsPage`, `SettingsTab.isNamed`), and on a 375-point screen the icons stand closer (`BarFit.spacing`).
- **`-UsualMailRule new`**, with `-UsualMailThread`, opens the sheet at launch (debug builds); a rule's id opens that
  one.

## Gotchas

- **The server counts only mail it would sort,** so a conversation the person wrote in isn't counted, not even the one
  the sheet was opened from. The form counts that one itself.
- **`UsualMailUI`'s tests run on the Mac,** where nothing of `#if os(iOS)` exists: the iPhone's rules are in types both
  have.
- **A menu picker's row on the iPhone opens from its value,** not from its name. The system's way, in every form.

## Tests

- **The Kit:** `RuleFormTests`, `RuleStoreTests`, `RuleWordsTests`, `MailStoreInboxTests`, `APIClientTests`.
- **The screens:** `RuleAskTests`, `RuleSheetTests` and `RulesTabTests` (in hosted windows, against `RuleServer`),
  `SettingsTabsTests`, `StripWordsTests`, `RowMenuTests`, `SenderWordsTests`.
- **On the screen,** so only with `USUAL_MAIL_ONSCREEN_TESTS=1`: removing a rule asks first, and a rule in the tab opens
  its sheet.

## Checked (2026-12-24)

- **Rules broken one at a time,** 119 of the Kit's and 89 of the screens'. The tests notice all of them, three of the
  screens' only on the screen.
- **On the iPhone 18 Pro's Simulator** (iOS 27.0), against the demo server: the tab and its seven icons; a suggestion
  used; a rule changed with the keyboard up, taken back and removed; "Always do this" from a row's menu, from a search
  result and from a sender's page; a rule that sorted 91 mails, and all of it taken back.
- **On the Mac,** a preview copy against the same server, by launch options: the sheet for a new rule and for one being
  changed, and the tab, in a large window and in the smallest.
- **Not checked:** a hand on a real Mac or iPhone, VoiceOver, a real mailbox, and the strip saying that the server
  refused a rule (its words are tested).
