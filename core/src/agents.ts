/**
 * Agents with limits a person can see (docs/contract-agents.md; the owner's order of 2026-12-23): what an agent may do in
 * each inbox, what it read and did, and connecting an outside assistant, such as Claude or ChatGPT, by signing in.
 */
import type { ActionInput, Device, Id, Inbox, IsoTime } from "./domain.ts";
import type { ListQuery } from "./service.ts";

/**
 * What an agent may do in an inbox, each including the one before: `read` its mail, write a `draft` a person sends, or
 * `act` on its mail under the inbox's trust. No agent sends mail, approves a proposal or throws mail away by itself.
 */
export const AGENT_LEVELS = ["read", "draft", "act"] as const;
export type AgentLevel = (typeof AGENT_LEVELS)[number];

/** What an agent may do, by inbox. An inbox that isn't in it is one the agent doesn't see. */
export type AgentLevels = Record<Id, AgentLevel>;

/**
 * What an agent may do at this moment: an inbox whose `agentAccess` is off is closed to it, whatever it was given. This is
 * the map to start from when a person changes something in it, since writing a level opens the inbox (`DevicePatch`).
 */
export function agentLevelsNow(agent: Pick<Device, "inboxIds" | "levels">, inboxes: readonly Pick<Inbox, "id" | "agentAccess">[]): AgentLevels {
  const open = inboxes.filter((inbox) => inbox.agentAccess && agent.inboxIds?.includes(inbox.id));
  return Object.fromEntries(open.map((inbox) => [inbox.id, agent.levels?.[inbox.id] ?? "act"]));
}

/** Where an assistant that signed in is from: the host of the document it is known by. Undefined for an agent with a token. */
export function agentHost(agent: Pick<Device, "app">): string | undefined {
  return agent.app === undefined ? undefined : new URL(agent.app).host;
}

/** What a person changes about an agent. */
export interface DevicePatch {
  /**
   * The whole map: an inbox left out is one the agent no longer sees. An inbox whose `agentAccess` is off gets it turned
   * on, and no other agent sees it because of that.
   */
  levels: AgentLevels;
}

/**
 * What an agent did, in its log. Reading: `listed` (a list), `searched`, `opened` (a thread with its messages), `file`
 * (a file of a message), `followed` (it is told of changes as they happen). Doing: `drafted`, `undrafted` (a draft
 * deleted), `acted` (an action or a decision), `proposed` (one that waits for a person's yes), `undid`, `rule` (made,
 * changed or deleted one), `guide` (changed an inbox's guide), `brief` (wrote one).
 */
export const AGENT_LOG_READS = ["listed", "searched", "opened", "file", "followed"] as const;
export const AGENT_LOG_DEEDS = ["drafted", "undrafted", "acted", "proposed", "undid", "rule", "guide", "brief"] as const;
export const AGENT_LOG_KINDS = [...AGENT_LOG_READS, ...AGENT_LOG_DEEDS] as const;
export type AgentLogKind = (typeof AGENT_LOG_KINDS)[number];

/**
 * The lists `AgentLogEntry.words` names for `listed`: the server's own lists, a category (`category:invoice`) and a stack
 * (`stack:reply_later`) among them. An interface shows one it doesn't know as "a list".
 */
export type AgentLogList =
  | "home" | "waiting" | "screening" | "tasks" | "answers" | "handled" | "triage" | "drafts" | "brief"
  | `category:${string}` | `stack:${string}`;

/**
 * The action `AgentLogEntry.words` names for `acted`, `proposed` and `undid`: its kind, with the category or the stack
 * after it; `decide` for decisions from the triage queue.
 */
export type AgentLogDeed = Exclude<ActionInput["kind"], "categorize" | "stack"> | `categorize:${string}` | `stack:${string}` | "decide";

/** One line of an agent's log: what it read, or what it did. */
export interface AgentLogEntry {
  id: Id;
  /** When. For the same thing done again in the same hour of the clock, one line with the last time. */
  at: IsoTime;
  kind: AgentLogKind;
  /** The inbox; absent for a list or a search across several. */
  inboxId?: Id;
  /** The thread, when it was about one. */
  threadId?: Id;
  /** The thread's subject as it is now; absent once the server no longer has the thread. */
  subject?: string;
  /**
   * For `listed` the list (`AgentLogList`), for `searched` what it searched for, for `file` the file's name, for
   * `drafted` and `undrafted` the draft's subject, for `acted` and `proposed` the action (`AgentLogDeed`), for `undid` it
   * too when it was one action, for `rule` the rule's text. At most `AGENT_LOG_WORDS_MAX` characters.
   */
  words?: string;
  /**
   * How many mails a list or a search gave it, or an action was for; for the rest, how many times it did this in that
   * hour.
   */
  count: number;
}

export const AGENT_LOG_WORDS_MAX = 200;
/** Entries older than this are deleted. */
export const AGENT_LOG_DAYS = 90;

/** An agent's log, newest first. */
export type AgentLogQuery = Omit<ListQuery, "inboxId">;

/** `ServerInfo.agents`: what this server can do for agents. */
export interface AgentsInfo {
  /**
   * The address to give an assistant that signs in, such as Claude or ChatGPT: the chat connector's (`…/mcp`). With
   * `https` it is the server's public address; with `http` it works only for an app on the server's own machine, which is
   * where the request asking came from. Absent when the server has no address an assistant can sign in at.
   */
  connect?: string;
}

/**
 * What an assistant's sign-in request carries (OAuth 2.1's authorization request), as the consent page's address had it.
 * Checked by the server, never trusted.
 */
export interface AgentSignInRequest {
  /** The query's parameters, by name; one named twice is refused. */
  query: Record<string, string>;
}

/** The app that asks, as its own published document says and as the server checked it. */
export interface AgentApp {
  /** Its `client_id`: the https address of its document. */
  id: string;
  /** The name its document gives. Anybody may write any name there; the host is what is proved. */
  name: string;
  /** The host its document is at: who it is. */
  host: string;
  /** Who runs it, for the hosts the server knows: "Anthropic", "OpenAI". */
  company?: string;
  /** Where the answer goes: a host, or `localhost` for an app on the person's own computer. */
  returnsTo: string;
}

/** What the consent page shows. */
export interface AgentSignIn {
  app: AgentApp;
  /** This app's earlier connections, which a new one may replace. */
  connected: Device[];
}

/** What a person answers there. */
export type AgentSignInAnswer =
  | { allow: false }
  | {
      allow: true;
      /** What the agent is called in the list of agents. */
      name: string;
      /** At least one inbox, each `read` or `draft`: `act` is given afterwards, on purpose, in the agent's own page. */
      levels: AgentLevels;
      /** The connection it replaces, which then ends once the app has signed in. */
      replaces?: Id;
    };

/** Where the person's browser goes next: the app's own address, with the answer. */
export interface AgentSignInDone {
  redirect: string;
  /** Why the request can't be granted, in words for the page, which then offers the way back instead of taking it. */
  refused?: string;
}
