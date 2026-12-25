// Devices and agents: what can reach the mail on this server, connecting an assistant that signs in, pairing codes for a
// new app or agent, and removing one. What a single agent may do and did is on its own page (agent.ts).
import { AGENT_LEVEL_WORDS, AGENT_LEVELS, agentLevelsNow, pairingLink, type AgentLevels, type Device, type Inbox, type PairingCode } from "@usualmail/core";
import type { ServerAddress } from "../http/address.ts";
import { html, type Html } from "../html.ts";
import { addressBody, addressCard, ASSISTANT_GUIDE, copyable } from "../view/address.ts";
import { alert, href, icon, notice, ownerCodeWhere, page, pageHead, postForm, type View } from "../view/layout.ts";
import { levelChoices, levelList } from "../view/levels.ts";
import { confirmStep, hatLabel } from "../view/parts.ts";
import { qrCode } from "../view/qr.ts";
import { clockTime, fullTime } from "../view/words.ts";
import { agentFacts, agentPath, removeAgent } from "./agent.ts";

/** `last` is true when this is the only app or browser paired: removing it makes the server a new owner's code. */
function appCard(view: View, device: Device, ownId: string, last: boolean): Html {
  const own = device.id === ownId;
  return html`<li class="card">
<p class="device-name">${icon(view, "person")}${device.name}${own ? html` <span class="badge">This browser</span>` : ""}</p>
<p class="meta">App · paired ${fullTime(device.createdAt)}${device.lastSeenAt ? html` · last seen ${fullTime(device.lastSeenAt)}` : ""}</p>
${confirmStep(view, {
  open: own ? "Sign out and remove…" : "Remove…",
  explain: last
    ? `${own ? "This browser's token stops working at once and you are signed out." : "Its token stops working at once."} No app or browser will be left paired, so the server makes a new owner's code at once: it ${ownerCodeWhere(view)}. Sign in with that code.`
    : own
      ? "This browser's token stops working at once and you are signed out. To use it again, sign in with a new code."
      : "Its token stops working at once. To use this app again, pair it with a new code.",
  action: `/devices/${encodeURIComponent(device.id)}/revoke`,
  confirm: own ? "Sign out and remove" : `Remove ${device.name}`,
})}
</li>`;
}

function agentCard(view: View, agent: Device, inboxes: Inbox[]): Html {
  const levels = agentLevelsNow(agent, inboxes);
  const open = inboxes.filter((inbox) => levels[inbox.id]);
  const closed = inboxes.filter((inbox) => agent.inboxIds?.includes(inbox.id) && !inbox.agentAccess);
  return html`<li class="card">
<p class="device-name">${icon(view, "agent")}${agent.name}</p>
<p class="meta">${agentFacts(agent)}</p>
${open.length ? givenLevels(open, levels) : html`<p class="meta">It sees no inbox.</p>`}
${closed.length
  ? html`<p class="hint">Agent access is off for ${closed.map((inbox) => inbox.name).join(", ")}, so it can't read ${closed.length === 1 ? "that inbox" : "those inboxes"} yet.</p>`
  : ""}
<div class="actions"><a class="button" href="${href(view, agentPath(agent.id))}">What it may do and what it did</a></div>
${removeAgent(view, agent)}
</li>`;
}

/** Each of these inboxes with what the agent may do in it. */
const givenLevels = (inboxes: Inbox[], levels: AgentLevels): Html =>
  html`<ul class="given">${inboxes.map((inbox) => html`<li>${hatLabel(inbox)}<span class="meta">${AGENT_LEVEL_WORDS[levels[inbox.id]!].name}</span></li>`)}</ul>`;

/**
 * Connecting an assistant that signs in: the address to give it, `connect` (`AgentsInfo`), with `https` for any assistant,
 * with `http` only for an app on this computer, and absent when the server has no address one can sign in at.
 */
function assistantCard(connect: string | undefined): Html {
  const everywhere = connect?.startsWith("https://") ?? false;
  const publicAddress = html`Claude and ChatGPT come from the internet, so they need your server at a public https address: <a href="${ASSISTANT_GUIDE}">what it takes</a>.`;
  const inClaudeCode = connect
    ? html`<p class="note">In Claude Code on ${everywhere ? "any" : "this"} computer, run this, then type <code>/mcp</code> there to sign in:</p>
<p>${copyable(`claude mcp add --transport http usual-mail ${connect}`, "assistant-command", "the command")}</p>`
    : "";
  return html`<section class="card" aria-labelledby="assistant-title">
<h2 id="assistant-title">Connect Claude or ChatGPT</h2>
${everywhere
  ? html`<p class="note">Give the assistant this address: in Claude as a custom connector, in ChatGPT as a custom MCP server. It sends you back to a page here, where you choose which inboxes it may read, and in which it may also leave drafts. No password or code leaves this server.</p>
<p class="address-lone">${copyable(connect!, "assistant-address", "the assistant's address")}</p>
${inClaudeCode}
<p class="note"><a href="${ASSISTANT_GUIDE}">The guide</a> has the steps and what to know first.</p>`
  : html`<p class="note">${publicAddress}</p>
${connect ? inClaudeCode : html`<p class="note">An app on the server's own computer, such as Claude Code, can sign in without one: open this page on that computer.</p>`}`}
</section>`;
}

/** What the page needs besides who may do what: `connect` is `AgentsInfo.connect`; `chosen` what the refused form had. */
export interface DevicesPageOptions {
  done?: string;
  error?: string;
  chosen?: AgentLevels;
}

export function devicesPage(
  view: View,
  { devices, inboxes, ownId, address, connect }: { devices: Device[]; inboxes: Inbox[]; ownId: string; address: ServerAddress; connect: string | undefined },
  o: DevicesPageOptions = {},
): Html {
  const apps = devices.filter((device) => device.kind === "person");
  const agents = devices.filter((device) => device.kind === "agent");
  return page(view, {
    title: "Devices and agents",
    section: "devices",
    signedIn: true,
    copy: true,
    body: html`${pageHead(view, {
      title: "Devices and agents",
      lede: "Everything that can reach your mail on this server. Each holds its own token; removing one ends it at once.",
    })}
${notice(view, o.done)}
${o.error ? alert(view, "error", o.error) : ""}
${addressCard(view, address)}
<div class="two">
<section class="block" aria-labelledby="apps-title"><h2 id="apps-title">Apps and browsers</h2>
${postForm(
  view,
  "/devices/pair-app",
  html`<div class="card-head"><h2>Pair an app</h2></div><p class="note">Make a code, then type it into the Usual Mail app on your Mac or iPhone with the address above, or on this dashboard's sign-in page in another browser.</p><div class="actions"><button class="button primary" type="submit">Make a code for an app</button></div>`,
  "card form",
)}
${apps.length ? html`<ul class="list">${apps.map((device) => appCard(view, device, ownId, apps.length === 1))}</ul>` : html`<p class="meta">None.</p>`}
</section>
<section class="block" aria-labelledby="agents-title"><h2 id="agents-title">Agents</h2>
<p class="note">An agent sees only the inboxes you give it, and never mail this server recognises as a one-time code, a sign-in link or a password reset. It can't send mail, approve its own proposals, connect or remove inboxes, or change settings other than the guide.</p>
${agents.length ? html`<ul class="list">${agents.map((agent) => agentCard(view, agent, inboxes))}</ul>` : html`<p class="meta">No agents yet.</p>`}
${assistantCard(connect)}
${postForm(
  view,
  "/devices/pair-agent",
  html`<div class="card-head"><h2>Connect an agent with a code</h2></div>
<p class="note">For one that takes a token instead of signing in, such as an agent you run yourself.</p>
${inboxes.length
  ? html`${levelList(AGENT_LEVELS)}
${levelChoices(inboxes, AGENT_LEVELS, o.chosen ?? {}, "(agent access is off)")}
<div class="actions"><button class="button primary" type="submit">Make a code for an agent</button></div>`
  : html`<p class="empty">Connect an inbox first.</p>`}`,
  "card form",
)}
</section>
</div>`,
  });
}

/**
 * For an app: the code as a pairing link (since 0.2.0), a QR code the iPhone's camera opens in the app, with the
 * address a phone reaches (the shared one, else Tailscale's, else the network's), and a link for the app on this Mac.
 * Nothing when no other device reaches the server and this page isn't on this machine either.
 */
function linkStep(code: PairingCode, address: ServerAddress): Html | "" {
  const phone = address.shared ?? address.network.find((item) => item.tailscale)?.url ?? address.network[0]?.url ?? null;
  const mac = address.shared ?? address.here;
  if (!phone && !mac) return "";
  return html`<section class="card pair-link" aria-labelledby="link-step-title">
<h2 class="step-label" id="link-step-title"><span class="step-n" aria-hidden="true">3</span>Or open it in the app</h2>
${phone
  ? html`<div class="qr-box">${qrCode(pairingLink(phone, code.code), "A QR code that opens the Usual Mail app with this server's address and code")}</div>
<p class="note">Point your iPhone's camera at it: it opens the Usual Mail app with the address and the code filled in. Then tap Connect.</p>`
  : ""}
${mac ? html`<p><a class="button" href="${pairingLink(mac, code.code)}">Open in the Usual Mail app on this Mac</a></p>` : ""}
<p class="meta">The app asks before it connects. The link holds the same code, so it works once too.</p>
</section>`;
}

/**
 * A new code, shown once, beside the server's address: the two things the app's "Connect to your server" asks for, in
 * its order and with its words, and for an app the same as a link and a QR code. An agent (`agent`: the inboxes it was
 * given, with its level in each) gets the address of the server and of its connector.
 */
export function pairingCodePage(view: View, code: PairingCode, address: ServerAddress, agent?: { inboxes: Inbox[]; levels: AgentLevels }): Html {
  const forAgent = agent !== undefined;
  const blocked = agent?.inboxes.filter((inbox) => !inbox.agentAccess) ?? [];
  // An agent most often runs on the server's own computer, so its address does when there is no other.
  const agentServer = address.shared ?? address.here;
  const addressStep = forAgent
    ? html`<section class="card" aria-labelledby="address-step-title">
<h2 class="step-label" id="address-step-title"><span class="step-n" aria-hidden="true">1</span>Server address</h2>
${agentServer
  ? html`<p class="address-lone">${copyable(agentServer, "agent-server", "the server's address", "large")}</p>
<p class="meta">The agent exchanges the code there, at <code>/v1/pair</code>. Its connector is at:</p>
<p>${copyable(`${agentServer}/mcp`, "agent-mcp", "the connector's address")}</p>`
  : html`<p class="meta">Open this page at the address the agent uses, and it shows here.</p>`}
</section>`
    : html`<section class="card" aria-labelledby="address-step-title">
<h2 class="step-label" id="address-step-title"><span class="step-n" aria-hidden="true">1</span>Server address</h2>
${addressBody(view, address, "pair-address", { large: true })}
</section>`;
  return page(view, {
    title: "Pairing code",
    section: "devices",
    signedIn: true,
    width: "list",
    copy: true,
    body: html`${pageHead(view, {
      title: forAgent ? "A code for your agent" : "A code for your app",
      back: { path: "/devices", label: "Devices and agents" },
      lede: forAgent
        ? html`Give your agent the server's address and this code. <a href="https://github.com/usual-labs/usual-mail/blob/main/mcp/AGENT-GUIDE.md">The guide for agents</a> says how each one is set up.`
        : html`In the Usual Mail app, under “Connect to your server”, type these two. If it asks for a password, choose “Use a pairing code instead”.`,
    })}
<div class="two pair">
${addressStep}
<section class="card" aria-labelledby="code-step-title">
<h2 class="step-label" id="code-step-title"><span class="step-n" aria-hidden="true">2</span>Pairing code</h2>
<p class="code">${code.code}</p>
<p>It works once and expires at ${clockTime(code.expiresAt)}.${forAgent ? "" : " You can also type it on the sign-in page of another browser."}</p>
${agent
  ? html`<p>With it, the agent may do this:</p>
${givenLevels(agent.inboxes, agent.levels)}
${blocked.length ? alert(view, "attention", html`Agent access is off for ${blocked.map((inbox) => inbox.name).join(", ")}. Turn it on in the inbox's settings, or the agent can't read it.`) : ""}`
  : ""}
<p class="meta">This page shows the code once. Leave it and it isn't shown again; make a new one if you need it.</p>
</section>
</div>
${forAgent ? "" : linkStep(code, address)}
<div class="actions"><a class="button large" href="${href(view, "/devices")}">Done</a></div>`,
  });
}
