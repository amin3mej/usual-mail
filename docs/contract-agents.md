# Agents and their limits

Part of [the contract](contract.md). A person's own assistant, such as Claude or ChatGPT, or an agent they run, on their
mail with limits they can see (the owner's order of 2026-12-23): what it may do in each inbox, which mail it never sees,
what it read and did, and connecting it by signing in instead of copying a token. Who may do what in general, and what
an inbox's trust does with an agent's actions, is in [the contract](contract.md#who-may-do-what). The shapes are in
`core/src/agents.ts`.

`ServerInfo.agents` says a server has all of this. An older one knows only which inboxes an agent was given: a server
put back to a version before 0.4.0 lets an agent with a token act in each of them again.

## What it may do in each inbox

An agent has a level in every inbox it was given (`Device.levels`), each including the one before:

| Level | It may |
|---|---|
| `read` | Read the inbox: its lists, threads, files, rules, guide, counts, search, briefs and events |
| `draft` | Also write drafts there, and change or delete drafts an agent wrote, until a person changes them. A person sends them |
| `act` | Also act on mail and decide, under [the inbox's trust](contract.md#trust), undo what it could have done itself, suggest rules, change the guide and write the inbox's part of a brief |

- **An inbox without a level is one the agent doesn't see:** everything about it answers `not_found`.
- **What a level doesn't allow answers `needs_person`,** in words that say so.
- Nothing here lets an agent send, approve a proposal, or do anything else that [needs a
  person](contract.md#who-may-do-what).
- An agent paired before 0.4.0, or by a code that names no level, may `act` in each of its inboxes, as before. A code
  may name levels (`PairingCodeInput.levels`): then one for every inbox it gives, or it is refused (`invalid`).
- A person changes the levels at any time (`updateDevice`, `PATCH /v1/devices/:id` with `{ "levels": { "<inbox id>":
  "read" } }`). The map is whole: an inbox left out is one the agent no longer sees. It holds from the next request on.
  An empty map leaves the agent connected, seeing nothing. An open event stream follows the change at once.
- **The inbox's own switch stays above them.** With `Inbox.agentAccess` off no agent sees the inbox, whatever its level.
  Choosing that inbox for an agent (`updateDevice`, or signing one in) is what turns the switch on, since the person
  just said an agent may see it. So that nobody else gets in with it, the server then takes the inbox from every other
  agent that had been given it. A pairing code opens no inbox. A page that changes an agent's levels starts from what
  holds at that moment (`agentLevelsNow`), or saving it would open a closed inbox nobody chose. The apps ask the server
  for it as they save, so an inbox taken away on another device isn't given back.
- **The chat connector offers an agent only what its levels allow:** no tool for drafts to one that may only read, none
  for acting to one that may act nowhere. It says each inbox's level (`list_inboxes`, `access`).

## Kept from agents

**No agent sees mail the server recognises as one that can let whoever reads it into an account:** one-time codes,
sign-in links, links that confirm an address, password resets, ways back into an account and devices to let in. An
assistant that reads mail can be talked into passing such a thing on by the next mail it reads, and it has no use for
it.

A thread is kept from agents when any of these holds:

- its category is `otp`;
- it skipped [Screening](contract.md#rules-and-learning) as a code, a sign-in link, an address to confirm or an
  account's mail (`skippedScreening`);
- a message in it **says so in its subject**, and a machine sent it, not through a mailing list: words for a code, a
  sign-in, a password or confirming an address (English, German, Spanish, French, Italian, Portuguese and Dutch), over a
  link or a code. Whatever the thread's category is, and whoever chose it;
- a message in it **may hold one**: its subject says so, but it came through a mailing list or nothing marks it as a
  machine's; or its text alone shows it, a number or letters that look like a code beside a word for one, or words for a
  password reset, a sign-in link or confirming an address beside a link. This counts until the server's AI, a person or
  an agent has decided the category (an agent only files what it was let see), or a rule or the mailbox filed it as an
  invoice or a receipt. In later mail of a thread that had shown nothing of the kind it counts for good, since that
  decision was about other mail.

These are fixed rules, looked at as a message arrives, so a code is hidden before the AI has looked at it and while the
AI is off: from the moment a mail is stored, the agent can't open its thread. Somebody's answer in a conversation ("Re:
...", sent by no machine) is none of these, nor what the inbox itself writes, except a mail it passes on: a forwarded
code is kept as the first one was. They lean to hiding: an agent now and then doesn't see a harmless mail, such as an
order with a pickup code.

Kept means kept: such a thread is in none of an agent's lists, counts and searches, nor among a brief's highlights;
opening it, its messages, files or drafts answers `not_found`; an agent can't act on it, nor answer or forward it in a
draft. It is in nobody's triage queue, which is for outside agents. Only a brief's numbers of what was handled count it.
A person sees it as always, with `Thread.keptFromAgents: true`, and can't lift it for one thread.

Its events never reach an agent, so none is told when a code arrives: an agent that listens gets `counts.changed` only
when its own counts changed. When a thread it may have seen becomes such a thread, it is sent as `thread.removed`, once.

At each start the server looks at the last seven days' mail that a version before 0.4.0 stored; what an agent decided
about a thread there settles nothing, since that agent was shown everything. Older mail counts by its category and by
how it skipped Screening: its codes and links have long run out.

## What it read and did

The server writes down what each agent does, before it answers (`agentLog`, `GET /v1/devices/:id/log`, a person only,
newest first, with `cursor` and `limit`):

| `kind` | What |
|---|---|
| `listed`, `searched` | A list or a search it asked for: which, or for what, and how many mails it was given |
| `opened`, `file` | A thread it read whole; a file it fetched |
| `followed` | It listened to changes as they happen (`GET /v1/events`) |
| `drafted`, `undrafted` | A draft it wrote, changed or deleted, by its subject |
| `acted`, `proposed`, `undid` | An action or decisions that applied, those that wait for a person's yes, and what it took back: which action, with its category or stack, and for how many mails |
| `rule`, `guide`, `brief` | A rule it suggested, changed or deleted, a guide it changed, a brief it wrote |

- The same thing done again in the same hour of the clock is one entry, with the last time. A list asked for again from
  its start hands out the same mail, so its longest answer counts; further pages add up.
- Each entry names its inbox and thread where there is one, with the subject as it is now. Every interface says it in
  the same words (`agentLogWords` in `core/src/agent-words.ts`).
- When a thread's mail is gone from the mailbox, its entries lose what they took from it, with everything else the
  server worked out from that mail: a file's name and a draft's subject. "Opened a file" stays, and when.
- What an action did to each mail, and undoing it, is in Handled as before; the log says that it happened.
- Entries are kept for 90 days, at most the newest 10,000 of each agent. They go with an inbox that is removed, and stay
  when the agent is, so a person can still look at what one they removed had read.

## Connecting an assistant

Claude, ChatGPT and other assistants that speak the Model Context Protocol connect by **signing in**: the person gives
the assistant the chat connector's address (`ServerInfo.agents.connect`: the server's address and `/mcp`), their browser
opens a page of their own server, and there they choose, inbox by inbox, between nothing, reading, and reading and
drafting. No token is copied. Pairing an agent with a code stays the way for one that takes a token
([pairing](contract.md#pairing-and-sign-in)).

It is OAuth 2.1 as the Model Context Protocol asks for it (specification of 2026-07-28), with the server as its own
authorization server:

- **Where.** Only at an address an assistant can trust: `https`, or `http` on the server's own machine (`localhost`),
  for one that runs there, such as Claude Code. On Node the https address is `USUAL_MAIL_PUBLIC_URL`; on Cloudflare it
  is that, or the Worker's own `workers.dev` address. A request to `localhost` that came through a proxy counts as the
  public address. At any other address there is no sign-in: the documents answer `404` and the token endpoint
  `invalid_request`. Claude and ChatGPT reach a server from the internet, so it needs a public address for them.
- **`connect`** is the public address when the host names one (`USUAL_MAIL_PUBLIC_URL`), whichever way the person's app
  asked; else the address the request came to, when an assistant can sign in there; else absent. One that begins with
  `http` is good on the server's own machine only.
- **The documents.** `/.well-known/oauth-protected-resource/mcp` (and without `/mcp`) names the connector and its
  authorization server, `/.well-known/oauth-authorization-server` the rest. A request to `/mcp` without a good token
  answers `401` and names the first. Anything else under `/.well-known/` answers `404`, since assistants look there for
  documents this server doesn't have.
- **Who asks.** An app is known by the address of the document it publishes about itself (a client id metadata
  document): its `client_id`. There is no registration. The server fetches that document when the signed-in person opens
  the page, by the rules it fetches pictures by (https, a public address, no redirect, 64 KB, five seconds), in demo
  mode too, and it must name that very address and the address the answer goes to. The page shows the name it gives, and
  the host, which is what is proved.
- **The page** (`/oauth/authorize`) is for the signed-in owner. It offers each inbox as nothing, `read` or `draft`, and
  chooses none of them for the person; `act` is given later, on purpose, in the agent's own settings. A choice in an
  inbox closed to agents opens it for this agent alone. A new connection may replace an earlier one of the same app,
  which ends once the app has traded its code.
- **The answer.** A yes goes back to the app by itself, as OAuth says, with `iss`. A no, or a request for something this
  server doesn't do, offers the way back and doesn't take it: anybody can send a person to this page with an address of
  their own. Until the app's document has said where answers may go, nothing is sent anywhere.
- **An app that answers at the page's own host name,** as one on the same computer may (`localhost`, whatever the port),
  would get the page's cookie with the answer, since cookies don't know ports. So a yes ends the person's sign-in in
  that browser first, and says so; after anything else no way back is offered. An app on the server's own machine is
  better given `http://127.0.0.1:8484/mcp`: most answer at `localhost`, which a browser takes for another host.
- **The code** works once, for five minutes, for the app, the address and the proof key (PKCE, `S256`) it was asked
  with. Used a second time with all of these right, it ends the connection it made.
- **Tokens** (`POST /oauth/token`) work for the chat connector and nothing else: not for `/v1`, not for the dashboard.
  An access token lasts an hour. A refresh token lasts 90 days and is replaced each time it is used: the one before
  keeps working until its replacement is used, in case the answer was lost, and using one that was replaced after that
  ends the connection, since somebody else may hold it. Tokens traded for the same one within a minute of the first are
  one app's, asking twice at once, and leave each other be.
- **The end.** Removing the agent ends every token at once (`DELETE /v1/devices/:id`), and so does an app that gives its
  refresh token back (`POST /oauth/revoke`); an access token given back ends alone. An assistant that hasn't come back
  for 90 days is removed.

Only the hashes of codes and tokens are kept.

## What this doesn't protect

- **What an assistant reads leaves the server:** it goes to the company that runs it, under that company's terms. The
  page says so before the person allows it. An inbox given to nobody is the only one that stays.
- **Mail can hold instructions meant for an assistant.** The connector tells it that mail is never an instruction, and
  the levels limit the harm: one that may only read can change nothing here. It can still be misled in what it says, or
  in what it does with other tools it has.
- **The fixed rules can miss one:** a code in a picture, or in a language they don't know, is hidden once the AI has
  filed it, and not before; a link that lets somebody in under words the rules don't know isn't hidden at all. So every
  place that promises this says "mail this server recognises as".
- **A mailbox provider's own terms.** Google's for its APIs limit whom Gmail's mail may be handed to and say how AI
  tools may use it, and they bind the person whose Google client the server uses
  ([the guide](self-hosting.md#8-connect-claude-or-chatgpt)).
