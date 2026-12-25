# Apps: agents (`Settings/AgentsSection.swift` and beside it)

The person's own assistants, what each may do and what it did (0.4.0). What the server does is in
[the contract](../contract-agents.md) and [server-agents.md](server-agents.md).

## What a person sees

**Settings, AI, "Agents":** every agent that may reach the mail, with what it may do in a line ("Read: Northwind Studio
· Read and draft: Harbor & Pine"), and "Connect Claude or ChatGPT…". The foot says what none of them ever sees.

**Pressing an agent** opens its sheet:

- **How it came and when it was last seen:** "Signed in from claude.ai · connected 14 Nov · last seen 42m ago".
- **"What it may do":** a choice for every inbox, Nothing, Read, Read and draft, or Read, draft and act. It holds as
  soon as it is chosen; there is no Save. An inbox closed to agents says that a choice here opens it for this one only.
- **"What it read and did":** the newest fifty entries, "Show older" for the next, each a sentence with where and when.
- **"Remove Claude…"** asks first and locks it out at once.

**"Connect Claude or ChatGPT…"** gives the address to paste, where in each to paste it, and Claude Code's command. When
the server has no public address it says that those two need one, and leaves only the command for the server's own
computer. The rest happens on the server's page in the browser.

**On a mail kept from agents** the reason in its More menu says "Kept from your agents", in an inbox agents may see.

On a server before 0.4.0 the tab has no such section.

## How it holds together

- **`AgentList`** (the Kit) has the agents and what the person last chose for each. A choice shows at once; what is
  chosen while the server is being asked goes to it next, so the last one stays. A refusal takes back what the server
  didn't take, and says why above "Done".
- **Every choice starts from what holds now** (`Device.levelsNow`), since the server takes a whole map and opens a
  closed inbox that is in it. So the list keeps only what the person chose, asks the server how the agent stands, and
  sends that with the choice in it: an inbox taken from the agent on the phone doesn't come back from the Mac.
- **Choosing a closed inbox takes it from the other agents,** so all of them are asked for again then.
- **No event tells of agents.** They are asked for as the section shows, and each time the app comes to the front: the
  person comes back from the browser where they connected one.
- **`loadInboxes()`** writes only over inboxes the device has. One disconnected while the answer was on its way would
  come back otherwise.
- **The words** for levels and log entries are core's, letter for letter (`AgentWords` in the Kit, held to
  `core/fixtures/agent-log.json` by a test); what only the apps say is in `AgentShownWords.swift`.
- **`-UsualMailAgent connect`**, or an agent's id, with `-UsualMailPlace settings -UsualMailSettingsTab ai`, opens a
  sheet at launch (debug builds).

## Gotchas

- **A picker shows, and gives back, only a tag of its selection's own type:** as optional as the options are.
- **A preview opened behind other windows never "comes to the front",** so the list loads as it appears too.
- **The sheet has one height on the Mac,** or it would jump as the log comes. Its content fades above "Done"
  (`fadesAtTheFoot()`), as the rule sheet's does.

## Tests

- **The Kit:** `AgentModelTests` (levels, the log's words, the address), `AgentStoreTests` (choosing, two choices at
  once, refusals, removing, the log's pages).
- **The screens:** `AgentWordsTests`, `AgentsSectionTests` (in hosted windows, against `AgentServer`),
  `ExplanationTests`, `LaunchOptionsTests`.

## Checked (2026-12-24)

- **Rules broken one at a time,** 53 of the Kit's and 42 of the screens'. The tests notice all of them.
- **On the iPhone 18 Pro's Simulator** (iOS 27.0), against the demo server: the section; an agent's sheet to its end;
  a level given, which the server then had; a closed inbox opened for one agent, which took it from the others; an agent
  removed; both forms of the connecting sheet; "Kept from your agents" on a sign-in code.
- **On the Mac,** a preview copy against the same server, by launch options: the section, an agent's sheet, both forms
  of the connecting sheet.
- **Not checked:** a hand on a real Mac or iPhone, VoiceOver, a refused choice by hand (a test has it), and connecting
  Claude or ChatGPT for real.
