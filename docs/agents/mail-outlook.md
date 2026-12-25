# Mail: the Outlook provider

Part of [mail.md](mail.md). Built 2026-12-24: Microsoft 365 and Outlook.com mailboxes over Microsoft Graph v1.0
(`createOutlookProvider`, kind `outlook`). What it writes to a mailbox and what it doesn't support is in
[the contract](../contract-sync.md#outlook).

- **Never run against Microsoft.** There was no account to try it on. It was built from Microsoft's documentation, read
  2026-12-23, and tested on Node against `FakeGraph`, a fake made from the same pages. Which facts are documented, and
  which are only assumed, is listed [below](#what-microsoft-documents).
- **How a mailbox gets connected** is the server's part ([server-microsoft.md](server-microsoft.md)), and so is which of
  a thread's messages move ([the contract](../contract-sync.md#a-threads-mail-in-outlooks-folders)).

## What is implemented

All of `MailProvider` except `watch` and `fromChecks`. It behaves as the [Gmail provider](mail.md#gmail) does unless
this note says otherwise. The code is in `mail/src/outlook/`, exported from `@usualmail/mail` and, without the IMAP code,
from `@usualmail/mail/outlook`:

| File | What it does |
|---|---|
| `provider.ts` | The provider, its options, `verify`, `sendAddresses` |
| `token.ts` | Access tokens, new refresh tokens, Microsoft's refusals in words |
| `client.ts`, `slots.ts` | Requests, batches, retries, waiting; four requests at once |
| `folders.ts`, `placement.ts` | What each folder means; categories to and from a placement |
| `sync.ts`, `cursor.ts` | Which part of a sync is next, the folders read again, a lost place; the cursor |
| `listing.ts` | The window listed newest first: the first sync, and again after a lost place |
| `visit.ts`, `delta.ts`, `check.ts` | The folders' changes; one folder's list of them; messages looked at once more |
| `messages.ts`, `large.ts` | Reading a message as MIME, or from its fields; attachments |
| `apply.ts` | Writing changes back |
| `send.ts`, `upload.ts` | Sending; adding files to a draft |
| `search.ts` | Searching the mailbox, opening a conversation |

`mail/src/web-api.ts` holds what Gmail and Outlook share: the `fetch` and clock they are given, `Gate` and `createGate`,
the backoff, `SendUnsure`.

| Option of `createOutlookProvider` | Default | Meaning |
|---|---|---|
| `largeMessageBytes` | 8 MiB | A message whose MIME is larger is read from Graph's fields, without its files' bytes |
| `messageConcurrency` | 4 | Messages and attachments held at once; ignored when `gate` is given |
| `gate` | none | A gate from `createGate`, shared with a host's other Gmail and Outlook providers |
| `maxRetries`, `timeoutMs` | 6, 60 s | Retries after the first try; one request (whole messages and files: 5 minutes at least) |
| `folderRefreshMs` | 5 minutes | How long the list of folders is good for |
| `foldersPerVisit` | 80 | With more folders, a visit looks at Outlook's own and some of the others in turn |
| `filterCap` | 5,000 | Microsoft's limit for a filtered delta query; only tests change it |

`OUTLOOK_SMALL_MEMORY` is `{ largeMessageBytes: 2 MiB, messageConcurrency: 2 }`, for a host with little memory. Its
reasons are [Gmail's](mail-gmail-large.md), and one gate serves both kinds.

## Signing in and requests

- **Every new refresh token is handed over** (`onRefreshToken`) and kept before the access token that came with it is
  used. When the server can't keep it, nothing is done with the new sign-in and the next call hands the same one over
  again. Many requests at once renew once.
- **A refused refresh** throws `MicrosoftTokenError`, named `SignInRefused`, with a `kind`: `token_refused` (the person
  signs in again), `client_refused` (the host mends the registration: its id, its secret, its tenant) or
  `admin_approval` (an administrator of the mailbox's organisation has to allow the app, or its sign-in rules keep it
  out). Microsoft's `error` decides, its AADSTS number picks the words. A refusal nobody can explain, and an endpoint
  that is down, are `MicrosoftTokenUnavailable`: nobody is asked to sign in again for them. A sign-in without the mail
  scope is a refused one too.
- **At most four requests at once** for one mailbox, a batch counting as many as it has parts, up to all four. After a
  429 or 509 the whole mailbox waits as long as Microsoft says (five minutes at most), or 1, 2, 4 … 32 s when it says
  nothing. 408, 500, 502, 503, 504 and broken connections are tried again after such a wait too.
- **Batches of twenty** for folders' changes, for looking messages up and for writing. Each part has its own answer, and
  only the parts that failed are sent again. **Writing takes twenty messages through all of it** (read, update, move)
  before the next twenty, so what was done counts when Microsoft stops answering, and categories somebody changes in
  Outlook meanwhile are read just before they are written.
- **What must not happen twice** (making a draft, adding a file, sending) is tried again only after an answer that says
  it wasn't taken (408, 429, 509), or when the connection was never made.
- **Times are judged by Microsoft's clock** (the `Date` of its answers), so a server whose own is wrong still tells new
  mail from old.
- **Errors** are our own words with Graph's most exact code, never Graph's words. No token, secret or upload address is
  in one, and the provider writes no log. The access token goes only to addresses under
  `https://graph.microsoft.com/v1.0/`: a link that leads elsewhere is refused, in an answer, in a cursor and in a
  search's page token.

## Folders

| Folder | Read as |
|---|---|
| Inbox | In the inbox. A folder inside it is a folder of its own |
| Sent Items | `outgoing`, out of the inbox. A folder inside it is a folder of its own |
| Archive, and every folder of the person's | Out of the inbox |
| Deleted Items, Junk Email, and every folder inside them | `trashed`, `spam` |
| Drafts, Outbox, Sync Issues, Conversation History, and every folder inside them | Not synced |
| Hidden folders and search folders | Not synced; Graph doesn't list the first, and the second show mail kept elsewhere |

Outlook's own folders are found by Graph's well-known names, never by what they are called, which follows the person's
language. The whole tree is read when the first sync begins and every five minutes after, at the next visit when a folder
is said to be gone, and once when mail is found in a folder not known yet.

## Sync

**The first sync** reads the folders, counts the window, and takes each folder's place: its first round of changes is
read to the end, only to know where to go on from. Then it lists `/me/messages` newest first from the window's start.
Each batch asks for mail received up to the second the last one ended in, leaving out what was sent from that second, so
nothing but that place has to be kept, and mail that arrives, moves or goes meanwhile shifts nothing. What changes while
it runs is in the folders' changes after it. A batch is one list request and one request for each message. Drafts and
mail in folders that aren't synced are counted by Graph and taken out of the total as they turn up.

**After it, each folder's list of changes** is followed to its end (a tour), twenty folders a request. An entry that says
everything (one folder, its flags, its dates) needs nothing more; one that is incomplete, was removed, or is named by two
folders is looked up. So a message that moved is `changed` where it is now, and `removed` only when Outlook no longer has
it or it is somewhere that isn't synced. When a page holds more than the call may still give, its place isn't moved past
it and it is asked for again in the next call; a page larger than a whole call goes into the cursor.

**Whole or `changed`.** The server doesn't say what it holds, so it is worked out, and in doubt a message goes whole,
which costs a request and changes nothing. A message goes whole when

- its newest date (received, made in the mailbox, or sent, unless that is still to come) is at or after the cursor's
  boundary, a day before the tour before last, and it isn't among the last 500 sent whole;
- it left Junk Email, or left Deleted Items without this provider having taken it out;
- its folder came out of one of them with it, and it is of the first sync's window;
- it was lately reported removed (the last 200 are known), or last reported from a bin and is out of it now.

A message that leaves a bin while the folders are being read can be `changed` at first, which the server ignores for
mail it doesn't hold; it goes whole when the bin has been read too, at the next tour at the latest.

**Looked at once more** (`check.ts`). A folder's changes say nothing of a message that came and went between two
readings. One that was reported from there all the same (by the listing, or because the folder it left named it) is noted
in the cursor with where that was, 200 at most, and looked up after the next tour of all folders, unless its folder has
told of it by then. One that is gone or somewhere else is told again.

**A folder with more than 5,000 messages** is first read with a filter from the window's start, to begin sooner. Graph
says at most 5,000 messages through such a link, in all its rounds together as far as is known, so they are counted. In
the background, ten pages of 200 a visit, the folder is read without a filter, and that link then takes the filtered
one's place; old mail brought into the folder meanwhile, which the filter hides, is found by this. A filtered link that
has said 5,000 is given up: during the first sync the folder begins again without a filter, later the window is listed
again.

**Folders that change.** A new folder is read from its beginning. One that is renamed, or moved without meaning something
else, is the same folder. One that means something else now (thrown into Deleted Items, or taken out) is read from its
beginning as that, and its old place two rounds more for what left it. When a folder is gone with its mail, which
messages went isn't known, so the window is listed again.

**A lost place** (`410`, or `syncStateNotFound`, `syncStateInvalid` or `resyncRequired`): what the call had is dropped,
every folder's link is tried, those that are lost get a new place, and the window the first sync had is listed again with
`reset`. Mail dated from a day before the boundary on goes whole, and so does mail changed since then that isn't in a
bin; the rest goes as `changed`.

**The cursor** is JSON with short names. A folder takes about 240 bytes when Graph's token is 130 characters long and 410
when it is 300 (Microsoft doesn't say how long they are), so twenty folders make 5 to 8 KB; the hashes of what was
sent and removed lately are 8 bytes each. Right after the first sync of a busy mailbox up to 200 noted ids add at most
some 30 KB, gone after a tour or two. A quiet visit is one batch request for every twenty folders, and when Graph gives
the same links again the cursor stays as it was.

## Reading, writing and sending

- **A message is read as MIME** (`$value`) and goes through the package's parser and sanitizer. Its size isn't known
  before, so it is read as a stream and dropped at `largeMessageBytes`; then, and when Outlook can't write it out, it is
  read from Graph's fields: who and what, the headers the parser needs, the text (left out with a sentence that says so
  when it is over the limit too), and the list of files. Those go through the same parser as a small MIME message.
- **Refused, or only late.** What is left out of a stored message stays out, so a refusal counts only when it comes again
  right after Outlook gave the message's id; then the message says what is missing, and one that gives nothing at all
  becomes a note that says so. A 408, 429, 503 or 509 left after the retries says nothing about a message, and neither
  does an Outlook that is down: the call fails, and the server makes it again from the same cursor. So a few bad seconds
  lose nothing, and a message Outlook never gives stops nothing.
- **Attachments' ids** are the position in the MIME with the size (`2.48213`), since Outlook writes the MIME anew each
  time, or Graph's own id (`g.…`) for a message read from its fields. A file whose size doesn't fit its position is
  found by its size when only one has it, and refused otherwise. A link to a file kept elsewhere isn't listed.
- **`apply`** works out all ops for one message together from where it is now, then writes at most one update and one
  move. A read flag alone asks nothing first. After a 409, a 412, or a 404 on the move it looks again and tries once
  more. An archive that can't be made fails only the moves to it. A message taken out of the archive or a folder of the
  person's is reported with that folder's id (`from`), and goes back there when an op names it (`folder`); the folders
  are read again first, and one that is gone, thrown away or not for filed mail is the archive instead.
- **`send`** composes the MIME, makes a draft of it, reads back its `internetMessageId`, adds the files that didn't fit,
  and sends the draft. An answer is made with `createReply` from the mail it answers (found by its Message-ID in that
  conversation, else the conversation's newest), so Outlook keeps it in the conversation; where that isn't possible it
  is an ordinary draft. The draft's recipients and subject are compared with the mail's and corrected.
  - 2,900,000 bytes of MIME fit into one request. Files that don't are added after, the largest first, the pictures the
    text shows last: up to 2,900,000 bytes in one request, above that in pieces of 3 MiB through an upload session.
    Where Outlook draws the line elsewhere, the other way is taken. A file over 150 MB is refused before anything is
    made.
  - Whatever fails before the draft is sent deletes it, and the error says that nothing was sent, why, and whether a
    draft may be left in Outlook.
  - Sending is never repeated. When its answer doesn't arrive, the draft is asked after 2, 4 and 8 s: gone or no longer a
    draft means sent; still a draft means `SendUnsure`, which says that the mail may have gone out.
- **`search`** writes the words, phrases, sender, recipients, subject, files and days in Outlook's search language, and
  judges the rest from each message (exact times, unread, our categories, Screening, archived). Every `AND` is written
  out. A search with nothing for that language goes through the mail newest first. A call reads at most eight pages of
  50 and then gives what it has with a page to go on from.

## The fake

`FakeGraph` (`mail/src/testing/fake-graph/`, exported from `@usualmail/mail/testing`) answers as one Outlook mailbox and
Microsoft's token endpoint, given as `fetch`. It refuses what the pages say is refused, and takes the harder case where
they leave room: entries with only what changed, removals named beside the message's new place, attachments in pages.

- **The mailbox:** `deliver`, `mailbox` (move, read, categories, delete, folders), `drafts.sent`, `delta.expire()`,
  `tokens`, `requests` and `taken()`, `peakInFlight`.
- **Faults:** `failNext(times, { status, code, retryAfter, match, drop })` for any status, `Retry-After`, or a connection
  that breaks before, after or without the request; `before(match, action)` for what happens between two requests.
- **Options** for a mailbox without some folders or without mail at all, tokens that stop working once replaced, a
  smaller cap or page, whole entries, messages that come back unsaid (Microsoft's known issue), sent mail that shows up
  late, replies filled in by Outlook, another line between one request and an upload.

## Checked

2026-12-24, on Node 22: `npm run test:outlook` 218 tests, all passing, and `test/unit/outlook-cursor.test.ts` 7.

- **The shared contract suite** (`contract.test.ts`, 25, its search part included), whose checks for mailboxes with
  labels beside the inbox now run for Outlook as for Gmail.
- **Its own** (189): `account` (tokens, refusals, `verify`, no secret in the connection, errors or logs), `requests`,
  `first-sync`, `changes`, `unsaid` (mail that came and went between two readings), `folders`, `large`, `apply`, `send`,
  `search`.
- **Anything, in any order** (`random.test.ts`, 4 groups): up to 45 random steps (mail arriving, moving, going, folders
  thrown away and brought back, places lost, answers failing, a new provider every few calls), after which what a server
  holds must be what the mailbox has. In a fifth of the runs a message that comes back to a folder isn't told of
  (Microsoft's known issue below), and every message gets one more change at the end, which must put it right. 24 runs
  come with the tests; 3,200 passed on the final code (`USUAL_MAIL_SEEDS=100000-102559` among them). Such runs found
  several faults the direct tests now cover, the filtered link that falls silent at its cap among them.
- **Each rule seen failing:** 125 rules in `src/outlook/` were broken one at a time on a copy; each time a direct test
  failed. Seventeen went unnoticed at first, and got a test.

## What Microsoft documents

Pages under `https://learn.microsoft.com/en-us/graph/` unless the address says otherwise.

| Fact | Page |
|---|---|
| Changes are followed folder by folder; links are used as given; `$filter` only by `receivedDateTime`, and then "only up to 5,000 messages"; `Prefer: odata.maxpagesize` | [delta-query-messages](https://learn.microsoft.com/en-us/graph/delta-query-messages) |
| `@removed` when a message "is deleted or moved from the folder", also outside the filter, as are changes of the read state | [api/message-delta](https://learn.microsoft.com/en-us/graph/api/message-delta) |
| Entries may repeat; `410 Gone` starts over; a token's life isn't fixed for Outlook, and its end is a 40X error "such as `syncStateNotFound`" | [delta-query-overview](https://learn.microsoft.com/en-us/graph/delta-query-overview) |
| With immutable ids, a message that leaves a folder and comes back may be missed | [known-issues](https://learn.microsoft.com/en-us/graph/known-issues) |
| `Prefer: IdType="ImmutableId"` on every request; the id survives moves in the mailbox, not one to an archive mailbox; folders' ids are constant | [outlook-immutable-id](https://learn.microsoft.com/en-us/graph/outlook-immutable-id) |
| `/me/messages/{id}/$value` gives a message as MIME, which Outlook doesn't store; a file's `$value` gives its bytes, a link's is refused with 405 | [outlook-get-mime-message](https://learn.microsoft.com/en-us/graph/outlook-get-mime-message), [api/attachment-get](https://learn.microsoft.com/en-us/graph/api/attachment-get) |
| A draft from base64 MIME sent as `text/plain`, and an answer's with `createReply`; the answer has the draft's `id`, `internetMessageId` and `conversationId` | [api/user-post-messages](https://learn.microsoft.com/en-us/graph/api/user-post-messages), [api/message-createreply](https://learn.microsoft.com/en-us/graph/api/message-createreply) |
| `POST …/send` answers 202 and moves the draft to Sent Items | [api/message-send](https://learn.microsoft.com/en-us/graph/api/message-send), [outlook-things-to-know-about-send-mail](https://learn.microsoft.com/en-us/graph/outlook-things-to-know-about-send-mail) |
| Files under 3 MB in one request; 3 to 150 MB in an upload session, in order, pieces under 4 MB, no `Authorization` for its address | [outlook-large-attachments](https://learn.microsoft.com/en-us/graph/outlook-large-attachments), [api/attachment-createuploadsession](https://learn.microsoft.com/en-us/graph/api/attachment-createuploadsession) |
| Well-known folder names; the list has only the root's folders, and leaves out hidden ones; search folders have their own type | [api/resources/mailfolder](https://learn.microsoft.com/en-us/graph/api/resources/mailfolder), [api/user-list-mailfolders](https://learn.microsoft.com/en-us/graph/api/user-list-mailfolders) |
| `/me/messages` covers the mailbox; what is sorted by comes first in the filter; 1 to 1,000 a page | [api/user-list-messages](https://learn.microsoft.com/en-us/graph/api/user-list-messages) |
| `isRead` and `categories` can be updated; a move answers 201; `hasAttachments` leaves out inline ones | [api/message-update](https://learn.microsoft.com/en-us/graph/api/message-update), [api/message-move](https://learn.microsoft.com/en-us/graph/api/message-move), [api/resources/message](https://learn.microsoft.com/en-us/graph/api/resources/message) |
| A new category in the mailbox's own list needs `MailboxSettings.ReadWrite` | [api/outlookuser-post-mastercategories](https://learn.microsoft.com/en-us/graph/api/outlookuser-post-mastercategories) |
| For one app and mailbox: 10,000 requests in 10 minutes, four at once, 150 MB uploaded in 5 minutes; 429 with `Retry-After` | [throttling-limits](https://learn.microsoft.com/en-us/graph/throttling-limits), [throttling](https://learn.microsoft.com/en-us/graph/throttling) |
| Batches of 20, each part with its own status, answers in any order; Outlook gets up to four parts at a time | [json-batching](https://learn.microsoft.com/en-us/graph/json-batching), [throttling-limits](https://learn.microsoft.com/en-us/graph/throttling-limits) |
| Error codes nest, and the most exact one known is to be used | [errors](https://learn.microsoft.com/en-us/graph/errors) |
| `$search` on messages: up to 1,000 results by the time they were sent; from, subject and body without a property; `recipients:` is To, Cc and Bcc | [search-query-parameter](https://learn.microsoft.com/en-us/graph/search-query-parameter) |
| Two restrictions on one property with only a space between match either of them | [KQL reference](https://learn.microsoft.com/en-us/sharepoint/dev/general-development/keyword-query-language-kql-syntax-reference); [Exchange's page](https://learn.microsoft.com/en-us/exchange/policy-and-compliance/ediscovery/message-properties-and-search-operators) says all of them, so each `AND` is written out |
| Each use of a refresh token gives a new one; the old isn't revoked by that and is to be deleted; 90 days | [refresh-tokens](https://learn.microsoft.com/en-us/entra/identity-platform/refresh-tokens), [v2-oauth2-auth-code-flow](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow) |
| The AADSTS numbers behind the words | [reference-error-codes](https://learn.microsoft.com/en-us/entra/identity-platform/reference-error-codes) |
| `Mail.ReadWrite`, `Mail.Send` and `User.Read` need no administrator by default and exist for personal accounts | [permissions-reference](https://learn.microsoft.com/en-us/graph/permissions-reference) |

## Not proved

Assumed, because no page says it, or pages disagree. The first try on a real mailbox should look at these.

- **Sync:** that `/me/messages` holds Junk Email too, and takes `$count` with a filter; what the 5,000 cap does to a
  link's later rounds; that `odata.maxpagesize` counts in later rounds, beside the id preference in one header, and in a
  batch's parts; that delta links work as a batch's relative addresses; that a move keeps `createdDateTime` and changes
  `lastModifiedDateTime` (only an example shows it); that times come in whole seconds.
- **The address:** which one Microsoft names for a personal account that signs in with another company's address: the
  inbox takes `mail`, else the sign-in name (`readAccount`), and that one stands on what it sends.
- **Reading along:** whether `createReply` changes the read state of the mail it answers.
- **Sending:** that files can be added to a draft made from MIME; that `createReply` with MIME keeps the conversation and
  adds nothing of the original's text (recipients and subject are corrected whatever it does); that a mail goes out under
  the Message-ID its draft had; whether an ordinary draft is put into a conversation by its In-Reply-To; whether a sent
  draft keeps its id (one page says so, another names sending as an exception; the check after an unclear send works
  either way); whether 3 MB means 3,000,000 bytes or 3 MiB; where a deleted draft goes; whether Outlook keeps a From that
  is another address of the account's.
- **Read receipts:** whether marking a mail read here sends the receipt its sender asked for. Outlook's own apps go by
  the mailbox's setting (always, never, ask); no page says what Graph does.
- **Filters and search:** filtering by `conversationId` and `internetMessageId`; asking for `contentId` by its type;
  how quotes are escaped inside `$search`, and a search made only of words to leave out.
- **Categories:** that Outlook shows ones that aren't in the mailbox's own list, with a `/` in the name, and takes two
  that differ only in case for one.
- **Codes** for an account without a mailbox (`MailboxNotEnabledForRESTAPI`, known only from answers in forums) and for a
  second folder of one name (`ErrorFolderExists`).

## Known limits

- A change made while a message is out of a folder and back may be missed (Microsoft's known issue above), and so may a
  move out of the inbox made here and taken back in Outlook before the next sync. The listing after a lost place, or the
  message's next change, puts it right.
- A message deleted for good and recovered much later comes back `changed`, so the server may not take it: only the last
  200 removed are known.
- Mail from before the window that was brought into the mailbox later is dropped when the window is listed again after a
  lost place, since the listing goes by when mail was received. Gmail does the same.
- Sent mail that a rule or the person moved out of Sent Items before the first sync isn't known as the mailbox's own.
- A folder whose changes Outlook always refuses, for a reason other than a lost place, stops the sync with that error.
  Leaving the folder out would miss its mail without a word.
- Outlook's flags, importance, reactions, Focused Inbox and "scheduled" mail aren't read. Microsoft's national clouds
  have other addresses and aren't supported.
- For later: the mailbox's own list of categories (colours), a work account's other addresses, notifications where the
  server has a public address, trusting Exchange's `Authentication-Results`.
