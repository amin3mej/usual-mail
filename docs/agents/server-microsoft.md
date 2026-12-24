# Server: signing in with Microsoft

How the server connects an Outlook inbox ([the contract](../contract-sync.md#connecting-outlook-by-signing-in-with-microsoft);
0.4.0, migration `0032_microsoft`). The provider behind it is [mail-outlook.md](mail-outlook.md), the apps' side is in
[apps-onboarding.md](apps-onboarding.md#outlook-or-microsoft-365-2026-12-24), the host's guide is
[microsoft-setup.md](../microsoft-setup.md). Tested with a stand-in for Microsoft made from its documentation. **It has
never run against Microsoft.**

## Where things are

| File in `src/microsoft/` | Holds |
|---|---|
| `sign-in.ts` | `microsoftSignInInfo` (for `GET /v1/info`), `startMicrosoftSignIn`, `finishMicrosoftSignIn`; the sign-ins under way are in `ctx.microsoftSignIns`, in memory only |
| `oauth.ts` | The address the browser opens, the code's exchange, the administrator's page, `MicrosoftRefusal` |
| `words.ts` | What a person reads, and which failure a refusal is (Microsoft's numbers, by the place where each is mended) |
| `credentials.ts` | What is sealed for such an inbox, and `keepRefreshTokens` |

`server_state.microsoft_client` is the registration a mailbox was last connected with (`{ clientId, tenant }`, no
secret). `MailServerOptions.microsoft` is the seam for tests and development: `fetch` for the token endpoint, `authority`
for the page the browser opens.

## Choices

- **Keeping the newest refresh token.** Microsoft gives a new one with every use of the last. `ProviderOptions.onRefreshToken`
  hands each over; `keepRefreshTokens` stores it under the server's lock, and only while the inbox still holds the
  credentials that provider was opened with. So a provider that is still finishing a request can't write its old
  sign-in over a new one. No provider call may run inside `ctx.lock.run`, or it would wait for itself (checked by hand on
  2026-12-24; none does).
- **`verifyWith` answers with the credentials to keep.** Asking whose mailbox it is already uses the token once, so what
  is sealed is what the provider was told last, not what came from Microsoft first.
- **The callback is checked before anything is used up:** scheme, host and state. An address that isn't this sign-in's
  leaves it waiting. After that the verifier is taken out at once, so the same address handed over twice is one exchange
  and one answer.
- **Labels beside the inbox, but messages move one by one.** `labelsOnly` (`sync/writeback.ts`) is true for Gmail and
  Outlook alike; `movesAlone` (`sync/folders.ts`) for Outlook only. `belongsAt` still says where the thread belongs, and
  `inboxMail` which of its messages go into the inbox with it: what is there, what the server took out (`messages.returns`),
  else the newest. Found by the end-to-end tests on 2026-12-24: with Gmail's rule alone, connecting a mailbox moved every
  older mail of a conversation with something in the Inbox out of the folder the person had filed it in, and so did each
  new reply. Copies of one mail
  are matched by what they say on IMAP and Outlook, which keep one in each folder, and by ref alone on Gmail
  (`sync/identity.ts`): a mail to oneself is two messages in Outlook, in Sent Items and in the Inbox.
- **Outlook sends from its own address only.** Microsoft doesn't tell this server which others an account may use, and an
  organisation's Exchange may put the account's own on the mail without a word (`sending/names.ts`, `service/inboxes.ts`).
- **Nothing trusts Microsoft's checker yet.** Whatever needs a proved sender (sender pictures, mail that skips Screening,
  unsubscribing by a signed header) is for Gmail alone, as before.
- **Cloudflare** has the provider with `OUTLOOK_SMALL_MEMORY` and Gmail's gate, so both kinds together stay within the
  object's memory ([server-cloudflare-limits.md](server-cloudflare-limits.md)).

## Tests

`test/microsoft-sign-in.test.ts` runs the real server and the real provider against `FakeMicrosoft`
(`mail/src/testing/fake-microsoft.ts`: Microsoft's page, the code's exchange with PKCE, one `FakeGraph` for each account)
through REST: starting, one organisation's registration, connecting, secrets in no answer, event or log, tokens replaced
on every use, a refused sign-in and the reconnect in place, another account's mailbox, credentials by hand, each refusal
with its words and the administrator's link, a callback that isn't this sign-in's, one used twice or by another device,
an inbox removed meanwhile.

`test/e2e-outlook.test.ts` is the mailbox behind it: sorting, stacks, snoozes and tasks as categories beside the person's
own, done and trash with their undo, what is done in Outlook read back, junk, a mail to oneself, a reply in its
conversation, older mail searched and opened, a sign-in no longer accepted. `test/e2e-outlook-folders.test.ts` is which
of a conversation's mail moves; 13 rules of `sync/folders.ts` and what calls it were broken one at a time on 2026-12-24,
and each time a test failed. `test/cloudflare/outlook.test.ts` signs in, syncs, opens a 5 MB file and moves mail in
workerd, and goes on with the newest sign-in after the object was reset.
