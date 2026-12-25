// One agent (docs/contract-agents.md): what it may do in each inbox, what it read and did, and removing it. The page of one
// that was removed stays for as long as its log does, so a person can still look at what it had read.
import {
  AGENT_LEVELS,
  AGENT_LOG_DAYS,
  agentHost,
  agentLevelsNow,
  agentLogWords,
  type AgentLevels,
  type AgentLogEntry,
  type Device,
  type Inbox,
  type Page,
} from "@usualmail/core";
import { html, type Html } from "../html.ts";
import { alert, href, icon, notice, page, pageHead, postForm, type View } from "../view/layout.ts";
import { levelChoices, levelList } from "../view/levels.ts";
import { confirmStep, hatLabel, hidden } from "../view/parts.ts";
import { fullTime } from "../view/words.ts";

export const agentPath = (id: string, rest = "") => `/devices/${encodeURIComponent(id)}${rest}`;

/** How an agent came here and when it was last seen: "Signed in from claude.ai · connected … · last seen …". */
export function agentFacts(agent: Device): string {
  const from = agentHost(agent);
  return [
    ...(from ? [`Signed in from ${from}`, `connected ${fullTime(agent.createdAt)}`] : ["Agent", `paired ${fullTime(agent.createdAt)}`]),
    ...(agent.lastSeenAt ? [`last seen ${fullTime(agent.lastSeenAt)}`] : []),
  ].join(" · ");
}

/** The step that removes an agent. With `stay` the person comes back to its page, whose log is kept. */
export function removeAgent(view: View, agent: Device, stay = false): Html {
  const again = agentHost(agent) ? "To use it again, connect it again from the assistant." : "To use this agent again, pair it with a new code.";
  return confirmStep(view, {
    open: "Remove…",
    explain: `It is locked out at once. ${again} What it read and did stays on its page for ${AGENT_LOG_DAYS} days.`,
    action: agentPath(agent.id, "/revoke"),
    confirm: `Remove ${agent.name}`,
    ...(stay && { fields: hidden("return", agentPath(agent.id)) }),
  });
}

export interface AgentPageData {
  id: string;
  /** Undefined once it was removed. */
  agent: Device | undefined;
  inboxes: Inbox[];
  log: Page<AgentLogEntry>;
  /** Where in the log this page begins, when it isn't at its newest. */
  cursor?: string;
}

export function agentPage(view: View, data: AgentPageData, o: { done?: string; error?: string; levels?: AgentLevels } = {}): Html {
  const { agent } = data;
  const title = agent?.name ?? "An agent you removed";
  return page(view, {
    title,
    section: "devices",
    signedIn: true,
    body: html`${pageHead(view, {
      title,
      back: { path: "/devices", label: "Devices and agents" },
      lede: agent ? agentFacts(agent) : `It is locked out. What it read and did stays here for ${AGENT_LOG_DAYS} days: keep this page's address if you want to come back to it.`,
    })}
${notice(view, o.done)}
${o.error ? alert(view, "error", o.error) : ""}
${agent
  ? html`<div class="two">
<div class="side-col">
${accessForm(view, agent, data.inboxes, o.levels ?? agentLevelsNow(agent, data.inboxes))}
<section class="card" aria-labelledby="remove-title">
<h2 id="remove-title">Remove</h2>
${removeAgent(view, agent, true)}
</section>
</div>
${logCard(view, data)}
</div>`
  : logCard(view, data)}`,
  });
}

function accessForm(view: View, agent: Device, inboxes: Inbox[], levels: AgentLevels): Html {
  return postForm(
    view,
    agentPath(agent.id, "/access"),
    html`<h2>What it may do</h2>
${levelList(AGENT_LEVELS)}
<p class="hint">Whatever you choose, it never sees mail this server recognises as a one-time code, a sign-in link or a password reset, and it can't send mail, approve its own proposals or change settings.</p>
${inboxes.length
  ? html`${levelChoices(inboxes, AGENT_LEVELS, levels, "(closed to agents; a choice here opens it for this one only)")}
<div class="actions"><button class="button primary" type="submit">Save</button></div>`
  : html`<p class="empty">There is no inbox here yet.</p>`}`,
    "card form",
  );
}

function logCard(view: View, { id, inboxes, log, cursor }: AgentPageData): Html {
  const byId = new Map(inboxes.map((inbox) => [inbox.id, inbox]));
  const older = log.nextCursor;
  return html`<section class="card" aria-labelledby="log-title">
<h2 id="log-title">What it read and did</h2>
<p class="note">Newest first, kept for ${AGENT_LOG_DAYS} days. The same thing done again in the same hour is one line. What it changed, and taking it back, is in <a href="${href(view, "/handled")}">Handled</a>.</p>
${log.items.length
  ? html`<ul class="log">${log.items.map((entry) => logLine(entry, entry.inboxId === undefined ? undefined : byId.get(entry.inboxId)))}</ul>`
  : html`<div class="empty-card">${icon(view, "agent", "md")}<div><p class="empty">${cursor ? "Nothing older." : "Nothing yet."}</p></div></div>`}
${cursor || older
  ? html`<nav class="pager" aria-label="Pages">${cursor ? html`<a class="button" href="${href(view, agentPath(id))}">Newest</a>` : ""}${
      older ? html`<a class="button" href="${href(view, `${agentPath(id)}?${new URLSearchParams({ cursor: older })}`)}">Older</a>` : ""}</nav>`
  : ""}
</section>`;
}

function logLine(entry: AgentLogEntry, inbox: Inbox | undefined): Html {
  return html`<li class="log-line"><p>${agentLogWords(entry)}</p><p class="log-where">${
    inbox ? hatLabel(inbox, "small") : entry.inboxId ? "" : html`<span>Across its inboxes</span>`
  }<time datetime="${entry.at}">${fullTime(entry.at)}</time></p></li>`;
}
