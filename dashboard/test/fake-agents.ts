// Agents' limits, as the fake service answers them (docs/contract-agents.md): their levels, which open an inbox closed to
// agents for that one only, their log, also of one that was removed, and an assistant that asks to sign in. What the server
// checks about an assistant is tested there; here a test says what it found (`app`, `refused`).
import {
  ServiceError,
  type AgentApp,
  type AgentLogEntry,
  type AgentLogQuery,
  type AgentSignIn,
  type AgentSignInAnswer,
  type AgentSignInDone,
  type AgentSignInRequest,
  type Caller,
  type Device,
  type DevicePatch,
  type Id,
  type Inbox,
  type Page,
} from "@usualmail/core";

export interface AgentsHost {
  call(method: string, args: unknown[]): void;
  person(caller: Caller, what: string): void;
  devices(): Device[];
  inboxes(): Inbox[];
}

/** What the sample agent, Claude Code, did: newest first. */
const LOG: AgentLogEntry[] = [
  { id: "log_7", at: "2026-11-16T09:01:00Z", kind: "listed", words: "home", count: 5 },
  { id: "log_6", at: "2026-11-16T08:56:00Z", kind: "drafted", inboxId: "inb_northwind", threadId: "thr_1", subject: "Renewal terms for next year", words: "Re: Renewal terms for next year", count: 1 },
  { id: "log_5", at: "2026-11-16T08:55:00Z", kind: "opened", inboxId: "inb_northwind", threadId: "thr_1", subject: "Renewal terms for next year", count: 2 },
  { id: "log_4", at: "2026-11-16T08:54:00Z", kind: "searched", inboxId: "inb_harbor", words: "deposit", count: 0 },
  { id: "log_3", at: "2026-11-15T17:20:00Z", kind: "proposed", inboxId: "inb_harbor", words: "done", count: 3 },
  { id: "log_2", at: "2026-11-15T17:19:00Z", kind: "acted", inboxId: "inb_northwind", words: "categorize:receipt", count: 2 },
  { id: "log_1", at: "2026-11-15T17:18:00Z", kind: "followed", count: 9 },
];

/** Claude, as its published document gives it. */
export const CLAUDE: AgentApp = {
  id: "https://claude.ai/oauth/mcp-oauth-client-metadata",
  name: "Claude",
  host: "claude.ai",
  company: "Anthropic",
  returnsTo: "claude.ai",
};
/** An app nobody here knows, on the person's own computer. */
export const DESK: AgentApp = { id: "https://desk.example/client.json", name: "Desk", host: "desk.example", returnsTo: "localhost" };

export class FakeAgents {
  /** Where an assistant signs in (`AgentsInfo.connect`); undefined where it can't. */
  connect: string | undefined = "https://mail.example.org/mcp";
  /** The app that asks, and the address its answer goes to. */
  app: AgentApp = structuredClone(CLAUDE);
  redirectUri = "https://claude.ai/api/mcp/auth_callback";
  /** Set: the request asks for what the server doesn't do, in these words. */
  refused: string | undefined;
  /** Each agent's log, newest first; one stays when its agent is removed. */
  readonly logs = new Map<Id, AgentLogEntry[]>([["dev_agent_1", structuredClone(LOG)], ["dev_agent_2", []]]);
  readonly #host: AgentsHost;

  constructor(host: AgentsHost) {
    this.#host = host;
  }

  async updateDevice(caller: Caller, id: Id, patch: DevicePatch): Promise<Device> {
    this.#host.call("updateDevice", [caller, id, patch]);
    this.#host.person(caller, "change what an agent may do");
    const device = this.#host.devices().find((item) => item.id === id);
    if (!device) throw new ServiceError("not_found", "No such device");
    if (device.kind !== "agent") throw new ServiceError("invalid", "Only an agent has levels: a person's device may do everything");
    const ids = Object.keys(patch.levels);
    for (const inbox of this.#host.inboxes().filter((item) => ids.includes(item.id) && !item.agentAccess)) {
      inbox.agentAccess = true;
      for (const other of this.#host.devices()) if (other.id !== id && other.inboxIds) other.inboxIds = other.inboxIds.filter((inboxId) => inboxId !== inbox.id);
    }
    Object.assign(device, { inboxIds: ids, levels: structuredClone(patch.levels) });
    return structuredClone(device);
  }

  async agentLog(caller: Caller, id: Id, query: AgentLogQuery): Promise<Page<AgentLogEntry>> {
    this.#host.call("agentLog", [caller, id, query]);
    this.#host.person(caller, "see what an agent read and did");
    const all = this.logs.get(id);
    if (!all) throw new ServiceError("not_found", "No such agent");
    const start = Number(query.cursor ?? 0);
    const end = start + (query.limit ?? 50);
    return { items: structuredClone(all.slice(start, end)), ...(end < all.length && { nextCursor: String(end) }) };
  }

  async agentSignIn(caller: Caller, request: AgentSignInRequest): Promise<AgentSignIn | AgentSignInDone> {
    this.#host.call("agentSignIn", [caller, request]);
    this.#host.person(caller, "connect an assistant");
    if (request.query.client_id !== this.app.id) throw new ServiceError("invalid", "This address doesn't come from an app that can be connected.");
    if (this.refused) return { redirect: this.#answer(request, { error: "invalid_request" }), refused: this.refused };
    return { app: structuredClone(this.app), connected: structuredClone(this.#connected()) };
  }

  async answerAgentSignIn(caller: Caller, request: AgentSignInRequest, answer: AgentSignInAnswer): Promise<AgentSignInDone> {
    this.#host.call("answerAgentSignIn", [caller, request, answer]);
    this.#host.person(caller, "connect an assistant");
    if (request.query.client_id !== this.app.id) throw new ServiceError("invalid", "This address doesn't come from an app that can be connected.");
    if (this.refused) return { redirect: this.#answer(request, { error: "invalid_request" }), refused: this.refused };
    if (!answer.allow) return { redirect: this.#answer(request, { error: "access_denied" }) };
    if (answer.replaces && !this.#connected().some((device) => device.id === answer.replaces)) throw new ServiceError("invalid", "The connection to replace isn't one of this app's");
    return { redirect: this.#answer(request, { code: "umc_sample_code" }) };
  }

  #connected(): Device[] {
    return this.#host.devices().filter((device) => device.app === this.app.id);
  }

  #answer(request: AgentSignInRequest, parameters: Record<string, string>): string {
    return `${this.redirectUri}?${new URLSearchParams({ ...parameters, ...(request.query.state && { state: request.query.state }), iss: "http://localhost:8484" })}`;
  }
}
