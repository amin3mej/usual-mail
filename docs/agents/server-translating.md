# Server: a mail in the person's language, and gists

How the server does what [the contract's page](../contract-translating.md) says, and how it writes `Thread.gist` (both
0.5.0, 2026-12-29). The apps' side is [apps-translating.md](apps-translating.md). Built and tested on Node and in local
workerd against a model that isn't one; the words of both requests were tried on Claude Haiku with made-up mail (below).
On 2026-12-30 the owner's server wrote the gists of its 46 open conversations with its own key, 18 to 44 characters long;
only counted, not read. No real mail was translated before the release.

## Where things are

| File | Holds |
|---|---|
| `src/translating/translate.ts` | `translate`: what is refused, the message, its requests at once, what comes back when there is no translation |
| `src/translating/pieces.ts` | A message's words taken apart into numbered pieces by line, cut into requests, checked and put back. Pure |
| `src/translating/prompt.ts` | The request: the server's words, and the lines in the marked data block. Pure |
| `src/translating/languages.ts` | A language tag as the server's own English name for it, and which way it runs |
| `src/translating/fake.ts` | The stand-in for tests and demo mode: English is "already", any other language is named before each piece |
| `mail/src/message/html-words.ts` | `@usualmail/mail/words`: the words of sanitized HTML with their places, and the HTML written again with others |
| `src/ai/prompt.ts`, `process.ts` | The gist, a field of the conversation's request (`conversationRequest`, `acceptGist`, `applyConversation`) |
| `src/ai/ask-again.ts` | `askGistsAgainOnce`: open conversations summarized before there were gists, once |
| `migrations/0039_gists.sql` | `threads.gist`; it also writes 0029's trigger `threads_tasks_unsettled` again, now for a removed thread that keeps only its gist: an older version forgets the rest of one, but doesn't know this column |

`GET /v1/info` says `translating: true`. The usage counts it as `translate`.

## Choices

- **The model gets words, never HTML.** A small model that writes a newsletter's HTML again takes a minute, costs many
  times the words, and may change a link. Here it can't: what isn't words never leaves the server.
- **Pieces of a line, not whole lines,** so bold words, links and buttons keep their look. The model sees a line's pieces
  in order and moves words between them where the language needs it.
- **Several requests at once,** about 3,000 characters each: a long newsletter takes as long as its slowest part. One
  that fails leaves its part as it was, and the answer says `partial`.
- **Never the AI's state.** As with a draft, a refused translation would otherwise stop the sorting of all mail.
- **A gist costs no request.** It is one more field in the answer that writes the summary, always asked for: the server
  doesn't know which device shows it.
- **Only conversations have one,** since Home lists nothing else. The column keeps it while a person moves a thread away
  and back; `otp` clears it.
- **Asked again once, like the payment details were** (`threads.payment_again` marks the thread; the answer's summary and
  task are left alone). It shares the marker `server_state.details_asked_again` with those, whose later ids 0.4.0 doesn't
  know: going back to it asks for the open receipts' and notifications' details once more. By the list prices of 2026-12-29 about 0.04 US cents a conversation, not measured.

## The request's words

Tried on 2026-12-29 on Claude Haiku: eight made-up mails in German, French, Japanese and Turkish, into English, German and
Persian. Links, layout and addresses came back in place, mail already in the language was said to be, and an instruction
hidden in a mail was translated, not followed. What the trials changed:

- German and Persian put verbs at the end, and a verb or a full stop got lost at a bold word: the words now say that they
  move to a later piece, and a piece that begins with a sign loses the space before it.
- Out of Japanese, words ran together where a tag had stood without spaces: a space is put in where two words would meet,
  unless the tag stood inside a word.

Six conversations' gists were good on the first try ("Sign 2027 contract renewal").

## Tests

`translating` (what is sent, what comes back, refusals, limits, trouble), `translating-pieces` (taking apart, putting back,
requests, languages), `ai-gists` (with the summary, undone, asked again) and `cloudflare/translating`; `linear` and
`ai-linear` time the reading against adversarial text. In mail, `html-words`.
