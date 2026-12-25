// What an agent may do in each inbox, and what it read and did (docs/contract-agents.md).

import { AGENT_LEVELS, AGENT_LEVEL_WORDS, AGENT_LOG_DAYS, agentLevelsNow, agentLogWords, type AgentLogEntry, type Device, type Inbox, type Page, type ServerInfo } from "@usualmail/core";
import { plain } from "../ai-words.ts";
import { clientFor, type Client } from "../client.ts";
import { flag, list, oneOf, text, type Command } from "../command.ts";
import { printJson, say } from "../context.ts";
import { Failure, UsageError } from "../errors.ts";
import { table, utc } from "../format.ts";
import { pick } from "../lookup.ts";

/** The levels in a command's --help. */
export const LEVEL_HELP = `${AGENT_LEVELS.map((level) => `${level.padEnd(7)} ${AGENT_LEVEL_WORDS[level].explain}`).join("\n")}

Whatever its level, an agent never sees mail the server recognises as a one-time code, a sign-in link or a
password reset, and can't send mail.`;

/** Whether the server limits what an agent does in an inbox, and keeps what it did: since 0.4.0. */
export const hasLimits = async (client: Client): Promise<boolean> => (await client.call<ServerInfo>("info")).agents !== undefined;
export const NO_LIMITS =
  "This server is older than 0.4.0: an agent may do everything in an inbox it was given, and nothing is written down about it. Update the server first.";

const SCENE = { listCommand: "usual-mail agent list" };

const agentsOf = async (client: Client): Promise<Device[]> => (await client.call<Device[]>("listDevices")).filter((device) => device.kind === "agent");
const pickAgent = (agents: Device[], ref: string): Device => pick(agents, ref, "agent", SCENE.listCommand, (agent) => [agent.name]);

export const agentAccess: Command = {
  name: "agent access",
  summary: "show or change what an agent may do in each inbox",
  usage: "usual-mail agent access <agent> [--inbox INBOX]... [--all] [--level LEVEL] [--json]",
  details: `
<agent>         the agent's id or name, as \`usual-mail agent list\` shows them
--inbox INBOX   an inbox to change it for: its id, name or address. Repeat it, or separate several with commas
--all           every inbox there is now
--level LEVEL   what it may do there from now on, or none to take the inbox away
--json          print the agent as the server gives it

${LEVEL_HELP}

Without --inbox, --all and --level it only shows what the agent may do. Choosing an inbox whose agent access is off
turns it on, for this agent alone.`,
  options: { inbox: { type: "string", multiple: true }, all: { type: "boolean" }, level: { type: "string" }, json: { type: "boolean" } },
  maxPositionals: 1,
  async run(ctx, { values, positionals }) {
    const ref = positionals[0];
    if (!ref) throw new UsageError("`usual-mail agent access` needs the agent: its id or name. `usual-mail agent list` shows them.");
    const level = oneOf(values, "level", [...AGENT_LEVELS, "none"] as const);
    const named = list(values, "inbox");
    if ((level !== undefined) !== (flag(values, "all") || named.length > 0)) {
      throw new UsageError("To change what it may do, pass --level and the inboxes: --inbox, or --all.");
    }
    const client = clientFor(ctx);
    let agent = pickAgent(await agentsOf(client), ref);
    const inboxes = await client.call<Inbox[]>("listInboxes");
    let opened: Inbox[] = [];
    if (level !== undefined) {
      if (!(await hasLimits(client))) throw new Failure(NO_LIMITS, "invalid");
      const chosen = flag(values, "all") ? inboxes : named.map((name) => pick(inboxes, name, "inbox", "usual-mail inbox list", (inbox) => [inbox.name, inbox.address]));
      const levels = agentLevelsNow(agent, inboxes);
      for (const { id } of chosen) {
        if (level === "none") delete levels[id];
        else levels[id] = level;
      }
      agent = await client.call<Device>("updateDevice", { params: { id: agent.id }, body: { levels }, scene: SCENE });
      opened = inboxes.filter((inbox) => !inbox.agentAccess && levels[inbox.id]);
      for (const inbox of opened) inbox.agentAccess = true;
    }
    if (flag(values, "json")) return printJson(ctx, agent);
    if (opened.length) say(ctx, `Turned on agent access for: ${opened.map((inbox) => inbox.name).join(", ")}. No other agent sees ${opened.length === 1 ? "it" : "them"}.`);
    const may = agentLevelsNow(agent, inboxes);
    say(ctx, `What ${agent.name} may do${level === undefined ? "" : " now"}:`);
    ctx.stdout.write(table(["INBOX", "MAY"], inboxes.map((inbox) => [inbox.name, may[inbox.id] ? AGENT_LEVEL_WORDS[may[inbox.id]!].name.toLowerCase() : "nothing"])));
  },
};

const DEFAULT_LINES = 50;
/** The most a page holds, as the server answers them. */
const PAGE = 200;

export const agentLog: Command = {
  name: "agent log",
  summary: "show what an agent read and did",
  usage: "usual-mail agent log <agent> [--limit N] [--json]",
  details: `
<agent>     the agent's id or name, as \`usual-mail agent list\` shows them; for one that was removed, its id
--limit N   at most this many lines, the newest first (default ${DEFAULT_LINES})
--json      print them as the server gives them

The server writes down what an agent lists, searches, opens and changes, and keeps it for ${AGENT_LOG_DAYS} days. The same
thing done again in the same hour is one line. What an agent changed can be undone on the dashboard's Handled page.`,
  options: { limit: { type: "string" }, json: { type: "boolean" } },
  maxPositionals: 1,
  async run(ctx, { values, positionals }) {
    const ref = positionals[0];
    if (!ref) throw new UsageError("`usual-mail agent log` needs the agent: its id or name. `usual-mail agent list` shows them.");
    const wanted = Number(text(values, "limit") ?? DEFAULT_LINES);
    if (!Number.isInteger(wanted) || wanted < 1) throw new UsageError("--limit takes a whole number above 0.");
    const client = clientFor(ctx);
    if (!(await hasLimits(client))) throw new Failure(NO_LIMITS, "invalid");
    // One that was removed is in no list, but its log is still there under its id.
    const id = ref.startsWith("dev_") ? ref : pickAgent(await agentsOf(client), ref).id;
    const entries: AgentLogEntry[] = [];
    let cursor: string | undefined;
    do {
      const query = { limit: String(Math.min(wanted - entries.length, PAGE)), cursor };
      const page = await client.call<Page<AgentLogEntry>>("agentLog", { params: { id }, query, scene: SCENE });
      entries.push(...page.items);
      cursor = page.nextCursor;
    } while (cursor !== undefined && entries.length < wanted);
    if (flag(values, "json")) return printJson(ctx, entries);
    if (!entries.length) return say(ctx, "It has read and done nothing yet.");
    const inboxes = new Map((await client.call<Inbox[]>("listInboxes")).map((inbox) => [inbox.id, inbox.name]));
    const where = (entry: AgentLogEntry) => (entry.inboxId === undefined ? "several" : inboxes.get(entry.inboxId) ?? entry.inboxId);
    // Subjects and file names come from whoever wrote the mail.
    ctx.stdout.write(table(["WHEN", "INBOX", "WHAT"], entries.map((entry) => [utc(entry.at), where(entry), plain(agentLogWords(entry))])));
    if (cursor !== undefined) say(ctx, `There is more: \`--limit ${wanted * 2}\` shows older lines too.`);
  },
};
