# A mail in the person's language

Part of [the contract](contract.md). A person asks, and the server's AI translates one message, which an app then shows in
the message's place (the owner's order of 2026-12-29, since 0.5.0). The shapes are in `core/src/translating.ts`.

**Nothing is saved.** The server gives the translation to the app that asked, and the app keeps it no longer than the mail
is open. The synced message, search, answers and quotes stay in the language it was written in. An agent can't ask for one.

## Asking

`POST /v1/messages/:id/translate` (`translate`, a person only) takes a `TranslateInput`, or no body:

- **`language`:** what to translate into, as a language tag: "en", "de", "pt-BR", "zh-Hant". English by default. The server
  gives the model its own name for the tag, never the tag a client wrote; one that names no language is `invalid`.

Any message a person can see may be translated, of done mail and of mail in Screening too. A one-time code and mail in the
trash are `conflict`; a message whose sender is blocked is `not_found`. One device may ask 20 times a minute
(`rate_limited` with the wait).

`ServerInfo.translating: true` says a server has this. An app offers it when that is there and the AI is set up.

## What it is asked

The `summarize` job's model does it, through the same service and key. A request holds the conversation's subject, on the
first one, and the message's words by line, each line in numbered pieces: the words between two tags. At most 24,000
characters are translated; a long message goes in several requests of about 3,000 characters at once, each sent once and
given up on after 45 seconds.

No sender's name, no other message and no file goes along. [What leaves the
server](contract-ai.md#what-leaves-the-server) has the words an app shows before a key is saved.

## What stays as it is

The model is given words and gives words back. **The server puts them where the old ones stood,** so the layout, pictures,
links and their addresses are the sender's own, as they were cleaned for the message:

- **A link or an email address standing in the text** is only named ("[link]", "[address]") and never sent. An `href`
  isn't sent either.
- **Numbers and signs** between words are shown to the model and stay as they are; program code isn't translated.
- **A piece the model leaves out,** or whose answer can't be used, stays in its own language (`partial`).
- **The words are text.** Each is written into the page escaped, so a model can add no tag, link or picture, whatever the
  mail told it to do.
- **The direction** follows the language: into Arabic, Hebrew or Persian the page runs from right to left, and back.

## What comes back

A `Translation`:

| Field | Holds |
|---|---|
| `messageId`, `language` | What was asked |
| `html` | The message's HTML in that language, cleaned and with its pictures decided as `Message.html` is |
| `text` | Its text, for a message shown as text |
| `subject` | The conversation's subject in that language |
| `already` | True: it is written in that language already, so nothing takes its place |
| `partial` | True: part of it stays as it was written |
| `ai`, `detail` | `working` when the service answered; else its state and why, in words for the person |

Without `html` and `text` there is no translation. The AI not being set up, paused, refused or too slow is an answer, not
an error, and never touches the AI's own status, so mail is sorted all the same. Each request counts in the usage as
`translate`; nothing about the mail is recorded.

## In an app

- **Translate** stands with Reply, Reply all and Forward at a mail's end. While it asks, the mail stays as it was.
- **The translation takes the mail's place,** its subject too, and says what it is. One press brings the original back.
- **The language is chosen in the app's settings,** on each device; English until then.
- **An answer quotes the original,** not the translation.
