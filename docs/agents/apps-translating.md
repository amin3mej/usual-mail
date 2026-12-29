# Apps: a mail in the person's language, and short titles

Two things the owner asked for on 2026-12-29 (0.5.0). What is translated and how is the server's ([the
contract](../contract-translating.md), [server-translating.md](server-translating.md)). Seen only as pictures in tests,
and never with a real translation: neither app was run.

## Translate

- **The button** (`Reading/TranslateButton.swift`) stands after Reply, Reply all and Forward at a mail's end, as words alone
  with an icon like them (`TextButtonLabel`). "Translate" asks; while it does, a small progress stands in the icon's place
  and a press stops it; then it says "Original" and brings the mail back.
- **The translation takes the mail's place** (`MailMessages`), its subject too, with a quiet line over the message:
  "Translated into English". The page goes to its top, since the button is at its end. A message unfolded while the
  translation shows is translated as well.
- **Beside the button** stands what it couldn't do: "This mail is already in German.", "Part of this mail stays as it was
  written.", or the server's words for why there is none.
- **Settings › AI › Translate into** (`TranslationLanguage`, key `translation.language`, kept on the device): 48 languages
  by their names in the person's own language, English until then. Another choice brings the original back.
- **Not offered** on a server before 0.5.0, without an AI key, for one-time codes and mail in the trash, and in the app's
  own sample. A stranger's mail in Screening has it alone, without the buttons that answer.
- **Answers and quotes** use the original.

`MailTranslation` (Kit, `Store/`) is one open mail's: what is asked, what came, whether it shows. Each message is asked for
once, and all of it is forgotten with the page. Nothing goes into the copy on the device.

## Short titles

- **Settings › Appearance › Home › Short titles** (`HomeSection`, key `home.shortTitles`, off until turned on, kept on the
  device): each row on Home has the conversation in a few words as its title (`MailThread.gist`) and only its sender under
  it.
- **Without a gist** (an older server, nobody sorted it yet, no AI) the title is the subject, and the sender still stands
  alone.
- `ShortWords` holds a row's words; only Home gives them to its list. Its tasks and the other pages stay as they are, and
  the open mail keeps its subject.

## Tests

`TranslationTests` (Kit: what is sent, when it is offered, the original until it is here, stopping, what is said) and
`TranslationViewTests` (UI: the languages, the words, the whole press in a window, short titles on Home); `AnswerTests` for
the buttons' row, which fits one line from 393 points on.
