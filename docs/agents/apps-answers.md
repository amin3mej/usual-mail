# Apps: answers owed (`Lists/ToReplyView.swift`, `Lists/OwedActions.swift`)

The To reply page's lists of who waits on whom (0.4.0). Who is on them is the server's
([the contract](../contract-answers.md), [server-answers.md](server-answers.md)).

## What a person sees

- **To reply holds three sections:** "Reply later" (the mail put there by hand), "You owe a reply" and "They owe you a
  reply", every inbox's, the longest waiting first. An empty one isn't shown. The number on the rail is all three.
- **A row** on the two lists says how many days it has waited, where the time would be, and has a button beside it: "Reply",
  or "Nudge" on the mail nobody answered. The round check is "No reply needed": the row goes, with Undo.
- **"No reply needed"** is also in the menu of any mail with an answer owed, wherever it is listed, and in the open mail's
  More menu.
- **"Answer one by one"** stands on top when at least two mails wait for the person ([apps-drafting.md](apps-drafting.md)).
- **On an older server** To reply is the hand-made list alone, as before (`MailStore.hasAnswers`).

## How it holds together

- **The Kit** reads both lists with every refresh, keeps `answerOwedBy` in the copy (migration `v6`) and applies
  `no_answer` at once. A done thread the complete list no longer names loses its answer in the copy but stays.
- **A nudge** (`ComposeTarget.nudge`) answers the newest mail, which is the person's own, to everyone it went to, and
  quotes it. A plain reply answers the newest mail of somebody else, as on the open mail.
- **The composer asks the server first** when the copy's messages don't reach the thread's newest mail: a device holds
  messages only of mail that was opened, so a reply from a list could have answered an old one. Offline it uses what it
  has.
- **A row names whom it waits for:** `HomeWords.sender` leaves out every address of the inbox, aliases too.

## Tests

`AnswersTests` and `NudgeTests` (Kit), `ToReplyTests` (screens). Tried on 2026-12-24 against the demo server: on the iPhone
Simulator a nudge written and sent, a reply sent, the check with Undo and both menus; on the Mac the page was looked at,
nothing pressed.
