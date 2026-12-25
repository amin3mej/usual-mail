# Apps: alerts (`UsualMailUI/Alerts`, `UsualMailAlerts`, `AppPhoneAlerts`)

Alerts for mail that matters on the Mac and the iPhone (0.4.0). What raises one and what it says is the server's
([the contract](../contract-alerts.md), [server-alerts.md](server-alerts.md)); the iPhone's way through Apple is the relay's
([relay.md](relay.md)).

## What a person sees

- **The system's question, once,** when mail first shows: not on the first screen, where nobody knows yet what for. On the
  iPhone only in a build that names a relay.
- **An alert** with who it is from, the subject and the AI's summary. A person's has "Done" and "Reply", a code's "Copy
  Code", a chosen sender's and a thread's that came back "Done". Pressing one opens its mail over whatever shows; someone
  new's opens from Screening. "Reply" opens the composer, from the address the mail came to.
- **None while the mail is in front of them:** on the Mac the mail window of the app in front, on the iPhone the app open.
  The test alert shows all the same.
- **They go away** once the mail is read, done or trashed anywhere: on the Mac at once, on the iPhone when the app opens.
- **Settings › Alerts** (`AlertsTab`, only on a server that raises alerts): this device's switch, a way to the system's
  settings when it refuses, on the Mac "Open Usual Mail when you log in", on the iPhone "Send a test alert" with how it
  went; each inbox's kinds and hours (`AlertsSheet`); the senders chosen on their own.
- **"Alerts from …"** in any mail's menu (`SenderAlertsMenu`: a row's menu, the open mail's More): Same as the inbox,
  Always, Never. Not for mail still in Screening.

## How it holds together

- **`UsualMailAlerts`** is a small module of the Kit without the database: `MailAlert` and opening a sealed one, what a
  notification says and its buttons (`AlertNotification`), and `KeychainPhoneReach`. The iPhone's extension links only this,
  as iOS gives an extension little memory.
- **`AlertDesk`** (one for the app) holds the switch, the permission and what a press does. `AlertCentre` is the system's
  notification centre behind a protocol, so tests use a stand-in.
- **The Mac app outlives its window.** Closing the window leaves the app following the server
  (`MailStore.keepFollowing`), and App Nap is held off while alerts are on, from the launch on, also when the Mac opened
  it at login without a window. Nobody is asked for permission then. After each connection it asks `GET /v1/alerts` for
  the last hour's and shows those it hasn't shown.
- **A press on an iPhone's "Done"** may start the app with no window at all: `session.restore()` gives it its store first.
- **The iPhone's way:** `PhoneAlerts` asks Apple for a token each time the app comes to the front; `PhonePush` gets a
  ticket from the relay (a new one every 30 days, or when the server had to forget the old one) and registers with the
  server. The key and the ticket are in a Keychain group of their own (`….UsualMail.alerts`), readable after the first
  unlock, on this device only. The sign-in is in the app's own group, which the extension can't read. Alerts turned off,
  or the server left, while that is on its way are taken back once it ends, or they would come for good.
- **A pressed alert may open a mail the device doesn't have** and can't fetch yet. It is asked for again as soon as the
  server is back (`MailStore.reloadOpenThread`).
- **`AppPhoneAlerts/NotificationService.swift`** opens the sealed alert. When it can't, iOS shows "New mail".

## Building it

- `USUAL_MAIL_RELAY` (`Config/Shared.xcconfig`, empty) is the relay's host without `https://`. Empty, the iPhone app has no
  alerts and Settings says so. `scripts/testflight.sh` takes it from the environment.
- The iPhone app needs the Push Notifications capability and the extension an App ID of its own
  (`….UsualMail.Alerts`); a free Apple team has no push, so its builds take the push lines out
  (`Config/UsualMail-iOS.entitlements` says which).
- `Config/iOS.xcconfig` holds what both iPhone targets share. The extension must not inherit `Phone.xcconfig`: it took an
  empty list of orientations from it.

## Gotchas

- **`UIApplication.shared` is nil while `App.init` runs.** `PhoneAlerts` is made there; it kept an empty reference and
  registering did nothing, without a word. `SystemApplePush` looks it up when asked.
- **A press is lost unless the notification centre has its delegate before the app has finished launching**
  (`AlertDesk.start`, from `App.init`).
- **A Mac app that crashed, was killed or was reopened by a restart comes back without its window:** macOS restores "no
  windows". A pressed alert then had no window to show, as only a window that had once shown knew how. The app itself now
  gives the way (`openWindow` on the scene), and coming to an app without windows opens one (`MacDelegate`).
- **A picker shows nothing chosen when its selection isn't of its tags' exact type:** `SenderAlerts` beside tags of
  `SenderAlerts?` compiled, showed a blank and chose nothing.
- **A simulated push never runs a notification extension** (`simctl push`, even with `mutable-content`). Only one through
  Apple does. So what the extension does is `UNNotificationContent.opened(with:)`, tested in the Kit.
- **macOS refuses notifications of an app in a temporary folder,** or whose bundle id several copies share ("Failed to find
  or validate client" in `usernoted`'s log).

## Checked

2026-12-23 and 24, against the demo server (how: [apps-runs.md](apps-runs.md)):

- **The Mac, its window closed:** a person's and a chosen sender's alert within half a second of the server raising it;
  pressed, the window back on that mail; a code's alert gone once its mail was read; alerts after the app came back without
  a window; the tab, the sheet and the menu.
- **An iPhone simulator:** the question, Apple's token, a ticket from the real relay's code, the test alert and an answered
  mail as banners, a press with the app closed, "Reply", "Done" with the app closed (done on the server), the tab, the sheet
  and a sender's choice.
- **Not tried:** a push through Apple, so the extension has never run on an iPhone; "Copy Code" on the phone; a press by
  hand on the Mac, and opening at login.
