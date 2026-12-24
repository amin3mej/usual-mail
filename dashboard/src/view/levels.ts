// What an agent may do in each inbox (docs/contract-agents.md), as the dashboard's forms ask for it: a row of choices for
// every inbox, and what was chosen, read back from the form.
import { AGENT_LEVEL_WORDS, type AgentLevel, type AgentLevels, type Inbox } from "@usualmail/core";
import { text, type Form } from "../http/context.ts";
import { flag, html, type Html } from "../html.ts";
import { hatLabel } from "./parts.ts";

/** What each of these levels lets an agent do. */
export function levelList(offered: readonly AgentLevel[]): Html {
  return html`<ul class="sent">${offered.map((level) => html`<li><b>${AGENT_LEVEL_WORDS[level].name}:</b> ${AGENT_LEVEL_WORDS[level].explain}</li>`)}</ul>`;
}

/** For each inbox, "Nothing" and these levels, with `chosen`'s picked. */
export function levelChoices(inboxes: Inbox[], offered: readonly AgentLevel[], chosen: AgentLevels, closedNote: string): Html {
  return html`${inboxes.map((inbox, index) => {
    const id = `level-${index}`;
    const now = chosen[inbox.id] ?? "none";
    const choice = (value: AgentLevel | "none", label: string) =>
      html`<label class="swatch" for="${id}-${value}"><input type="radio" id="${id}-${value}" name="${fieldOf(inbox)}" value="${value}"${flag("checked", value === now)}>${label}</label>`;
    return html`<fieldset class="swatches"><legend>${hatLabel(inbox)}${inbox.agentAccess ? "" : html` <span class="meta">${closedNote}</span>`}</legend>
${choice("none", "Nothing")}${offered.map((level) => choice(level, AGENT_LEVEL_WORDS[level].name))}</fieldset>`;
  })}`;
}

/** The levels a form chose, for the inboxes there are, and of those offered. */
export function levelsFrom(form: Form, inboxes: Inbox[], offered: readonly AgentLevel[]): AgentLevels {
  const levels: AgentLevels = {};
  for (const inbox of inboxes) {
    const level = offered.find((one) => one === text(form, fieldOf(inbox)));
    if (level) levels[inbox.id] = level;
  }
  return levels;
}

const fieldOf = (inbox: Inbox): string => `level-${inbox.id}`;
