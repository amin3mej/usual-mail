# Alerts

Part of [the contract](contract.md). The types are in `core/src/alerts.ts`. Since 0.4.0; a server before it leaves
`ServerInfo.alerts` out and raises none, and an app then shows no setting for them.

An alert is for mail that matters: out of the box a person writing and a code someone is waiting for, nothing else. The
server decides, once per message, so every device tells of the same mail; whether a device shows alerts at all is that
device's own switch.

## What raises one

| Kind | When | Unless |
|---|---|---|
| `person` | new mail in a `conversation`, from a sender who is let in | the inbox's "people" is off, or it is outside the inbox's hours |
| `code` | new mail in `otp` that holds a one-time code or a sign-in link | the inbox's "codes" is off |
| `sender` | new mail of any kind from a sender the person chose "always" for | never held back by the hours |
| `new_sender` | the first mail of someone not let in, held in Screening | the inbox's "new senders" is off (it is, until turned on), or outside its hours |
| `come_back` | a thread comes back at the time the person chose | nothing: the person chose the time |
| `send_failed` | a mail the person sent didn't go out | nothing |

- **Only new mail someone else sent:** not the first sync's history, not mail brought in from a search of the mailbox,
  not mail from the inbox's own address or another inbox's on this server.
- **Only while it is still news.** Its own time is at most an hour ago (`ALERT_MAX_AGE_MS`), so a server that catches up
  after it was off stays quiet about yesterday. When the mailbox was last read within the hour, mail up to a day old still
  counts: it came since then, held up on its way or dated by a clock that is off. And by the moment of deciding it is
  still unread, and its thread isn't trashed or waiting to come back, nor done (a code, or a sender chosen "always",
  alerts also when a rule files their mail away as done).
- **Never** from a blocked sender or one the person chose "never" for, and none while the inbox is paused.
- **A message raises one alert at most.** When a second mail joins a thread before the first was decided, only the newer
  one alerts.
- **While nobody has sorted it** (`unknown`: no AI key, or the AI is failing or slow) plain rules decide: mail from a
  sender let in that doesn't look machine-sent and carries no List-Id is a person's; machine-sent mail in which the
  server finds a code is a code. Anything else stays quiet.

## When

- Mail the server's AI is about to sort waits for it, so a newsletter raises nothing and the alert can carry the summary:
  45 seconds at most (`ALERT_WAITS_MS`), then the plain rules decide. When the AI can't run, or was asked to slow down,
  they decide at once. Mail nobody waits for (sorted by a rule, or with no AI in use) alerts as it is stored.
- A stranger's mail held at the screening gate waits for the gate, so a code that skips Screening still alerts.
- Whatever was waiting when the server stopped is decided at its next start, by the same hour.
- How soon mail itself arrives is the sync's ([sync](contract-sync.md#sync)): at once on IMAP, at the next look on Gmail.

## Each inbox's choice

`Inbox.alerts` (`InboxAlerts`), changed by a person with `PATCH /v1/inboxes/:id` (`alerts`, each field on its own):

- `people` and `codes`, on at first; `newSenders`, off at first.
- `hours`, `null` at first (any time): on which `days` (1 Monday to 7 Sunday) and between which times `people` and
  `newSenders` alert, in the time zone the app sets with them, since a server often runs in UTC. A `to` at or before
  `from` is on the next day and belongs to the day it starts on: Friday 22:00 to 06:00 ends on Saturday morning, and
  00:00 to 00:00 is the whole day. What arrives outside the hours raises nothing later either: it is in Home.

**Chosen senders** (`AlertSender`), per inbox: `always` alerts for every mail from that address, whatever its category,
in Screening too, and whatever the hours; `never` for none of it. `PUT /v1/alerts/senders` sets one, `default` lets the
sender follow the inbox again; at most 500 per inbox. Removing an inbox removes them. Each change sends
`alert.sender.changed` to people's devices.

## What it says

`MailAlert`: `title`, `subtitle` and `body`, composed by the server so that the Mac and the phone say the same.

| Kind | Title | Subtitle | Body |
|---|---|---|---|
| `person`, `sender` | the sender's name, and the inbox's when there are several: "Anna Berg · Northwind" | the subject | the AI's summary, or the mail's first words |
| `code` | "Code: 482 913", or "Sign-in link", "Confirmation link" | who it is from, by the code pill's rule: the domain, with the name only for a sender let in | the inbox's name |
| `new_sender` | "Someone new: ada@quillpad.example" | the subject | "Waiting in Screening" |
| `come_back` | the subject | who it is with | "Back, as you asked", or "Nobody has answered yet" |
| `send_failed` | "Not sent" | the subject | why, in the draft's own words |

- **A code is in its alert** (the owner's order of 2026-12-23), so it can be read and copied without opening the app.
  Whether a locked phone shows it is the person's setting in iOS and macOS ("Show Previews"). A sign-in link is never in
  one: the alert says there is one and opens the mail, as the pill does
  ([the newest one-time code](contract-ai.md#the-newest-one-time-code)).
- A stranger is named by their address, never by their display name alone, which anyone can write.
- **The server keeps none of these words.** It keeps which alerts it raised (their ids, kinds and times) for a day, so
  that nothing alerts twice. Nothing of an alert is ever logged.

## Reaching a Mac

`alert.raised` on the event stream carries the `MailAlert`, to people's devices only, never an agent's. It is sent once.
The Mac app shows it itself, as long as it runs, with its window closed too. An app that was cut off (a Mac asleep, no
network) asks `GET /v1/alerts?since=<time>`: the last hour's at most, oldest first, less those whose thread was read, done
or trashed meanwhile.

## Reaching an iPhone

iOS wakes a closed app only for a message from Apple's push service, and only the app's maker can send one. So a small
service of the maker's, the relay (`relay/`), stands between a person's server and Apple. **It can't read the mail:**

1. The app gets its device token from Apple and gives it to the relay (`POST <relay>/v1/tickets`). The relay stores
   nothing: it answers with a **ticket**, the token sealed with the relay's own key, good for 180 days.
2. The app makes a random 32-byte **key**, keeps it in the phone's Keychain, and gives its own server the relay's
   address, the ticket and the key (`PUT /v1/devices/me/push`). The server keeps the three encrypted, like its other
   secrets, and drops them when the device is removed.
3. For each alert the server seals the `MailAlert` with the key (AES-256-GCM) and hands the relay the ticket and the
   sealed bytes (`POST <relay>/v1/send`). The relay opens the ticket and passes the sealed bytes on to Apple beside the
   words "New mail".
4. On the phone the app's notification extension opens them with the key and shows the alert. If it can't, the phone
   shows "New mail".

| | Learns | Doesn't learn |
|---|---|---|
| The relay | the server's network address, or its domain when it runs on Cloudflare (which may be the person's own name); the phone's network address, when it asks for a ticket; the phone's device token; when and how large an alert is; whether two are about the same thread (a hash made with the key) | anything in the mail, who wrote it, which inbox it is in, what kind of alert it is |
| Apple | the phone's device token, when and how large an alert is, whether two are about the same thread | the same, and the server |

- **The relay's address** is the app's: a build setting, so whoever builds the app under their own name runs their own
  ([relay](../relay/README.md)). The server takes `https` addresses only, follows no redirect and waits 10 seconds at
  most.
- **An answer of `gone` or `refused`** (Apple no longer knows the phone, or the relay the ticket) makes the server forget
  the registration. The app gives its registration again at every opening, and the answer (`PushRegistered`) says whether
  the server still had it: if not, the app asks the relay for a fresh ticket and gives that. It also takes a fresh one
  every 30 days. A `limited` or `failed` send is tried twice more, after 2 and 10 seconds, then dropped and logged without
  its words.
- `POST /v1/devices/me/push/test` sends "Alerts are on" to the caller's own phone and answers how it went, so a person can
  see the whole way work.

## What an app adds

- Its own switch, per device, and the system's permission, asked once mail first shows.
- Buttons: on a person's alert "Done" and "Reply"; on a chosen sender's and a come-back's "Done"; on a code's "Copy Code".
  "Reply" opens the composer: nothing is sent from an alert. Pressing the alert opens its thread, a stranger's Screening.
- A thread's newer alert replaces its older one, and an alert goes when its thread is read, done or trashed elsewhere: on
  the Mac at once, on the phone the next time the app opens.
- None is shown while the person has the mail in front of them.
- On the iPhone, a build that names no relay offers no alerts and says so.

**Not built:** a count on the app's icon, a sound of one's own, alerts that break through a Focus, and telling only the
device in use.
