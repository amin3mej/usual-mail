# Server: agents and their limits

How the server does what [the contract](../contract-agents.md) says (0.4.0, migration `0036_agents.sql`): what an agent
may do in each inbox, the mail it never sees, the log of what it read and did, and signing an assistant in. The chat
connector is [mcp.md](mcp.md), the page a person answers on is [dashboard.md](dashboard.md), the apps' side is
[apps-agents.md](apps-agents.md).

## Where things are

| File in `src/` | Holds |
|---|---|
| `codes/lets-in.ts` | Whether one mail can let its reader into an account: `letsIn` answers nothing, may or says |
| `service/kept.ts` | Whether a thread is kept from agents, on a row (`isKept`) and in SQL (`agentsMaySee`); what a message that joins counts (`markOf`) |
| `service/access.ts` | `mayOpen`, `seenBy`, `levelIn`, `requireLevel`: every method an agent may call goes through these |
| `service/agents.ts` | Whom a token stands for (`callerOf`), an agent as it is now (`agentNow`), changing levels (`updateDevice`), opening a closed inbox for one agent (`openInboxes`) |
| `service/agent-log.ts` | Noting what an agent read and did, reading it, pruning it |
| `service/hearing.ts` | Which events reach whom (`GET /v1/events`) |
| `service/counts.ts` | Counts from one read, twice: people's, and agents' without what is kept from them |
| `oauth/sign-in.ts` | An app's request read and checked, and the person's answer |
| `oauth/app.ts` | The document an app publishes about itself, and where its answers may go |
| `oauth/tokens.ts` | A code or refresh token traded, an access token's caller, the ends of a connection |
| `oauth/routes.ts` | The two public documents, `/oauth/token` and `/oauth/revoke`, with OAuth's own errors |
| `demo/agents.ts` | The demo's three agents and their logs |

In the database: `messages.letsIn` and `threads.letsIn`, `devices.levels` and `devices.app`, `pairing_codes.levels`, and
the tables `agent_log`, `agent_codes` and `agent_tokens` (migration 0036), with `agent_log_thread` (0038): forgetting a
thread clears its entries' words in the same batch (`logWordsClearing`, for `sync/forget.ts`), and a store may forget
thousands of threads at one start. An entry written after that, for a file still being fetched, looks at the thread as
it is written.

## How a mail is kept from agents

1. As a message is stored, `markOf` puts what it shows on it, under the lock, and the same batch raises the thread's
   mark (`raiseMark`); a new thread has its first message's from the start. So no moment has a code's words in a thread
   that is still open. The thread's mark is the most of those of its mail that is still there, worked out whenever the
   thread is.
2. `letsIn` reads 1,000 characters of the subject and 4,000 of the readable text, with the same finder as the code the
   apps show, and phrases in seven languages. The inbox's own mail shows nothing unless it passes one on: by the start
   of its subject, or from the line "Forwarded message" on.
3. **"Says"** (the subject names it, a machine sent it, no mailing list) hides the thread whatever anybody files it as.
   **"May"** (the text alone, a list's mail, mail nothing marks as a machine's) hides it until somebody has decided what
   it is.
4. Lists, counts and searches take the condition in SQL; one thread, its messages, files and drafts take it on the row.
   A test holds the two together over every thread there can be.
5. An answer is read in several statements, and reads take no lock. What reads a thread's words after the thread
   (`threadDetail`, `searchLocal`, `triageQueue`) looks at the thread once more before it answers an agent.

About 0.006 ms for a mail like the sample's, under 1 ms for a megabyte of the very words it looks for (2026-12-24, on
the development Mac).

## How an assistant is signed in

1. The app reads the two documents, then opens `/oauth/authorize` in the person's browser. The dashboard asks
   `agentSignIn`, which reads the app's own document each time: nothing about apps is stored.
2. The person's answer goes through `answerAgentSignIn`, which checks the request from the start again, since the page's
   form carries it. A yes writes a code's hash with everything it was given for. No agent exists yet.
3. The app trades the code: only then is the agent made (`devices.app` is the app's address), its inboxes opened, the
   connection it replaces ended, and the first tokens written, in one batch.
4. A refresh token is ended when one it was traded for is used. A used code and an ended refresh token end the
   connection when they come back.

## Choices

- **Two columns, not the text looked at for each request.** Every list, count and search of an agent asks whether a
  thread is kept, so it is worked out once, as the mail arrives.
- **`messages.letsIn` may be null: not looked at yet.** At every start the server looks at the last seven days' mail
  that has none, twenty at a time, the newest first (`lookAtStoredMail`). A flag "done once" would miss the mail an
  older version stored while a server was put back to it.
- **`threads.letsIn` isn't null,** so the condition can be turned round in SQL.
- **What only may be such mail counts for good when it joins a thread somebody had settled** (`markOf`). A code could
  otherwise come in a thread filed as an invoice, and an agent would see it.
- **An event is looked up anew for each agent,** one after the other: its levels, and whether the thread is still for
  it. A thread that becomes kept is sent as removed, since the agent may hold a copy: once, and not when its first mail
  kept it from the start (`mayHaveSeen`), nor counts that stay the same. An agent that hears when a code arrives knows
  when to ask somebody for it.
- **An agent's own filing settles a thread for it.** It could otherwise lose a mail by filing it, and not take that
  back. It lets nobody in: an agent files only what it was let see, and mail that joins afterwards counts for good.
- **A forwarded mail is judged as the first one was.** The inbox's own mail is open to agents, so a code passed on to a
  colleague would have shown there.
- **The log is written before the answer goes out,** and when it can't be, the answer doesn't go either.
- **Looks from a list's start count once an hour with their longest answer.** An agent that polls every minute would
  otherwise have "read" thousands of mails.
- **`act` for an agent with no levels stored** (`levelIn`), so agents from before 0.4.0 go on as they were. A pairing
  code that names levels names one for each of its inboxes, or it is refused: whoever chose `read` for one didn't mean
  the widest for another by leaving it out.
- **A signed-in agent is a row in `devices`** like a paired one, so removing, listing and the log need nothing of their
  own. Its `tokenHash` is `oauth:<id>`, which no token hashes to.
- **Refresh tokens traded within a minute of the first leave each other be.** Claude Code and others refresh in several
  windows at once, and strict rotation would end the connection.
- **A code used twice ends the connection only when the proof key is right too.** A code alone can be seen in an
  address.
- **The public address comes from the host** (`Host.publicOrigin`, `Host.requestOrigin`), never from a header the server
  doesn't trust.

## Known corners

- **A server put back to an older version** knows no levels: an agent with a token may act in each of its inboxes again.
  Its signed-in assistants stop working there, since it knows no such tokens. Coming back, both are as they were.
- **Mail older than a week, stored before 0.4.0,** is kept only by its category and by how it skipped Screening.
- **The words are fixed.** A code in another language, or in a picture, shows until the AI files it.

## Tests

`lets-in` (every phrase, in the subject and in the text), `kept-from-agents`, `kept-meanwhile` (a code stored between
two reads of one answer), `kept-routes` (each route an agent may call, against threads it mayn't see in every place, and
what it hears), `agent-levels` (each route that changes something, at each level), `agent-log`, `agent-sign-in`,
`agent-tokens`, `agent-sign-in-routes`, `client-address`; in workerd, `cloudflare/agents`. `assistant.ts` plays the app.
A new route an agent may call fails `kept-routes` and `agent-levels` until it is in them.

The rules were broken one at a time, about 440 of them; each is noticed but for five no test tells apart:

- a person needs no level (a missing one would be `act`, which is the same);
- a log's rows deleted with their inbox by name (the foreign key does it too);
- `readApp`'s look for a document fetcher, which is there for the types;
- a mail reported again judged only when its words changed, which saves work;
- an access token's kind, which its prefix has said already.

**Tried with the real Claude Code** (2.1.358, 2026-12-24), against the demo server on the same Mac, with a home folder
and a Keychain of its own and a headless Chrome in the person's place: `claude mcp add`, then `claude mcp login`. It
read the two documents, asked with its own document as `client_id`, S256 and the connector's address as `resource`, and
got its answer at `http://localhost:<port>/callback`; `claude mcp list` then said "Connected". Removed by the person
here, it said "Needs authentication" at its next look; signed out there, it was gone from this server's list. No model
asked it anything, and no token was old enough to be renewed. Signed in again on 2026-12-25 with the server at
`http://127.0.0.1:8799` and at `http://localhost:8799`: its own address was sent no cookie either time. The browser
stayed signed in to the dashboard at the first and was signed out at the second, as
[contract-agents.md](../contract-agents.md) says.

**Not tried:** Claude and ChatGPT themselves, which need a server at a public address. The server's fetcher has read the
real documents of all three (2026-12-24), and the connector's test signs in with the protocol's own client library.
