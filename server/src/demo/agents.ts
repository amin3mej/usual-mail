// The demo's agents (docs/contract-agents.md): the two the sample's mail and actions name, and an assistant that signed in,
// with what each may do and what it read and did. What they did is what the sample says they did; what they read is made
// up to go with it.

import type { Actor, AgentLevels, SampleData } from "@usualmail/core";
import { agentLog, agentTokens, devices, type AgentLogRow } from "../db/index.ts";
import { insertChunks } from "../db/params.ts";
import type { Host } from "../host.ts";
import { REFRESH_TTL_MS } from "../oauth/tokens.ts";
import { deedOf } from "../service/agent-log.ts";

interface DemoAgent {
  id: string;
  name: string;
  levels: AgentLevels;
  /** For the one that signed in. */
  app?: string;
  since: string;
  seen: string;
}

const AGENTS: DemoAgent[] = [
  {
    id: "dev_agent_1", name: "Claude Code", since: "2026-11-10T14:40:00Z", seen: "2026-11-16T09:01:00Z",
    levels: { inb_northwind: "act", inb_harbor: "act", inb_personal: "act" },
  },
  { id: "dev_agent_2", name: "Hermes", since: "2026-10-04T10:00:00Z", seen: "2026-11-15T13:12:40Z", levels: { inb_personal: "act" } },
  {
    id: "dev_agent_3", name: "Claude", app: "https://claude.ai/oauth/mcp-oauth-client-metadata", since: "2026-11-14T16:20:00Z", seen: "2026-11-16T08:47:30Z",
    levels: { inb_northwind: "read", inb_harbor: "draft" },
  },
];

type Entry = Omit<AgentLogRow, "id" | "at"> & { at: string };
const entry = (agentId: string, at: string, kind: Entry["kind"], words: string | null, more: { count?: number; inboxId?: string; threadId?: string | null } = {}): Entry =>
  ({ agentId, at, kind, words, count: more.count ?? 1, inboxId: more.inboxId ?? null, threadId: more.threadId ?? null });

const READ: Entry[] = [
  entry("dev_agent_1", "2026-11-16T08:59:00Z", "listed", "home", { inboxId: "inb_northwind", count: 3 }),
  entry("dev_agent_1", "2026-11-16T08:54:00Z", "opened", null, { inboxId: "inb_northwind", threadId: "thr_1", count: 2 }),
  entry("dev_agent_1", "2026-11-16T05:01:00Z", "listed", "triage", { count: 3 }),
  entry("dev_agent_1", "2026-11-15T13:14:00Z", "searched", "shipped after:2026-10-15", { inboxId: "inb_personal", count: 1 }),
  entry("dev_agent_2", "2026-11-15T13:12:10Z", "listed", "triage", { inboxId: "inb_personal", count: 1 }),
  entry("dev_agent_3", "2026-11-16T08:47:30Z", "file", "Invoice-2026-118.pdf", { inboxId: "inb_harbor", threadId: "thr_6" }),
  entry("dev_agent_3", "2026-11-16T08:47:00Z", "opened", null, { inboxId: "inb_harbor", threadId: "thr_6" }),
  entry("dev_agent_3", "2026-11-16T08:46:00Z", "searched", "invoice"),
  entry("dev_agent_3", "2026-11-14T16:24:00Z", "listed", "answers", { inboxId: "inb_northwind", count: 2 }),
  entry("dev_agent_3", "2026-11-14T16:22:00Z", "searched", "from:dana", { inboxId: "inb_northwind" }),
];

/** What the sample says the agents did. */
function done(sample: SampleData): Entry[] {
  const by = (actor: Actor | undefined) => (actor?.kind === "agent" ? actor.agentId : "");
  return [
    ...sample.actions.map((record) =>
      entry(by(record.actor), record.at, record.state === "proposed" ? "proposed" : "acted", deedOf(record.action), { inboxId: record.inboxId, threadId: record.threadId })),
    ...sample.drafts.map((draft) => entry(by(draft.createdBy), draft.updatedAt, "drafted", draft.subject, { inboxId: draft.inboxId, threadId: draft.threadId ?? null })),
    ...sample.rules.map((rule) => entry(by(rule.createdBy), rule.createdAt, "rule", rule.text, { inboxId: rule.inboxId })),
    entry(by(sample.brief.writtenBy), sample.brief.createdAt, "brief", null),
  ].filter(({ agentId }) => agentId !== "");
}

/** Writes the agents, none of whom has a token anybody holds, and their logs. */
export async function seedAgents(host: Host, sample: SampleData, at: (time: string) => number): Promise<void> {
  const { db } = host;
  for (const { id, name, levels, app, since, seen } of AGENTS) {
    await db.insert(devices).values({
      id, name, kind: "agent", inboxIds: Object.keys(levels), levels, app: app ?? null, tokenHash: `demo:${id}`, createdAt: at(since), lastSeenAt: at(seen),
    });
    // Without a refresh token that still works, an assistant that signed in would be taken for one that never came back.
    if (app) await db.insert(agentTokens).values({ tokenHash: `demo:${id}`, agentId: id, kind: "refresh", createdAt: at(seen), expiresAt: at(seen) + REFRESH_TTL_MS });
  }
  const entries = [...READ, ...done(sample)].sort((a, b) => a.at.localeCompare(b.at));
  const rows = entries.map((said, index): AgentLogRow => ({ ...said, id: `log_${String(index).padStart(3, "0")}`, at: at(said.at) }));
  for (const chunk of insertChunks(agentLog, rows)) await db.insert(agentLog).values(chunk);
}
