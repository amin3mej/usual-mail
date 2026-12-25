// Connecting an assistant that signs in, such as Claude or ChatGPT (docs/contract-agents.md, "Connecting an assistant"):
// the page where the person decides, and the ones before and after it. Nothing is chosen for the person, so one click, or
// one that somebody else aimed, lets nothing in. Only a yes goes back to the app by itself: anybody can send a person here
// with an address of their own, so everything else offers the way there and doesn't take it.
import { AGENT_SIGN_IN_PATHS, type AgentApp, type AgentLevel, type AgentLevels, type AgentSignIn, type Device, type Inbox } from "@usualmail/core";
import { html, type Html } from "../html.ts";
import { isLocalHost } from "../http/session.ts";
import { alert, href, page, pageHead, postForm, type View } from "../view/layout.ts";
import { levelChoices, levelList } from "../view/levels.ts";
import { checkbox, hidden, selectField, textField } from "../view/parts.ts";
import { fullTime } from "../view/words.ts";

/** What an assistant can be given here. To act on mail is given afterwards, on purpose, in the agent's own page. */
export const SIGN_IN_LEVELS = ["read", "draft"] as const satisfies readonly AgentLevel[];

/** What the form was sent with, to show it again as it was. */
export interface Said {
  name: string;
  levels: AgentLevels;
  /** The connection to replace, or none. */
  replaces: string | undefined;
}

/**
 * Before anything else for somebody another site sent here: their browser kept back the cookie that says who they are
 * (SameSite=Strict). This page is this site's own, so what it goes on to gets the cookie.
 */
export function arrivingPage(view: View, next: string): Html {
  const to = href(view, `/sign-in?next=${encodeURIComponent(next)}`);
  return page(view, {
    title: "Connect an assistant",
    signedIn: false,
    narrow: true,
    refresh: to,
    body: html`${pageHead(view, { title: "One moment", lede: "Checking whether this browser is signed in." })}
<div class="actions"><a class="button large" href="${to}">Go on</a></div>`,
  });
}

/** The question itself. `request` is the address's query, which the form carries back to be checked again. */
export function connectPage(view: View, { app, connected }: AgentSignIn, inboxes: Inbox[], request: string, said: Said, error?: string): Html {
  return page(view, {
    title: `Connect ${app.name}`,
    signedIn: false,
    narrow: true,
    body: html`${pageHead(view, { title: `Connect ${app.name}?`, lede: "It asks to read your mail on this server. You choose in which inboxes, and can end it at any time." })}
${error ? alert(view, "error", error) : ""}
${whoAsks(view, app)}
${postForm(
  view,
  AGENT_SIGN_IN_PATHS.authorize,
  html`${hidden("request", request)}
${inboxes.length
  ? html`<h2>What it may do</h2>
${levelList(SIGN_IN_LEVELS)}
${levelChoices(inboxes, SIGN_IN_LEVELS, said.levels, "(closed to agents; a choice here opens it for this one only)")}
${limits(app)}
${textField({ id: "assistant-name", name: "name", label: "Name", hint: "What it is called in your list of agents.", value: said.name, required: true, maxlength: 80 })}
${replaceField(connected, said.replaces)}
<div class="actions"><button class="button primary large" type="submit" name="answer" value="allow">Allow</button><button class="button large" type="submit" name="answer" value="deny">Don't allow</button></div>`
  : html`<p class="empty">There is no inbox here yet. <a href="${href(view, "/inboxes/new")}">Connect one</a>, then start again from the assistant.</p>
<div class="actions"><button class="button large" type="submit" name="answer" value="deny">Go back without connecting</button></div>`}`,
  "card form",
)}`,
  });
}

/** Who the app is: the name it gives itself, and what is proved, which is where it is from. */
function whoAsks(view: View, app: AgentApp): Html {
  const local = app.returnsTo === "localhost";
  return html`<section class="card" aria-labelledby="who-title">
<h2 id="who-title">Who asks</h2>
<dl class="facts">
<div><dt>It calls itself</dt><dd>${app.name}</dd></div>
<div><dt>It is from</dt><dd>${app.host}${app.company ? ` (${app.company})` : ""}</dd></div>
<div><dt>Your answer goes to</dt><dd>${local ? "an app on this computer" : app.returnsTo}</dd></div>
</dl>
${app.company
  ? ""
  : alert(view, "attention", `Usual Mail doesn't know ${app.host}. An app can give itself any name: only where it is from is proved. Allow it only if you know who runs ${app.host}.`)}
${local ? alert(view, "attention", `Any app on this computer can say that it is ${app.name}. Allow it only if you just started this in an app here.`) : ""}
<p class="note">Allow it only if you started this yourself, just now. If a link or a message brought you here, don't.</p>
</section>`;
}

/** What holds whatever is chosen, and what this doesn't protect from. */
function limits(app: AgentApp): Html {
  return html`<ul class="sent">
<li><b>It never sees</b> mail this server recognises as a one-time code, a sign-in link or a password reset.</li>
<li><b>It can't</b> send, sort, delete or approve anything.</li>
<li><b>What it reads leaves this server:</b> it goes to ${app.company ?? "whoever runs the app"}, under their terms.</li>
<li><b>A mail can hold words meant to mislead an assistant.</b> Give it only the inboxes it needs.</li>
<li><b>You can look up what it read and wrote,</b> and change or end this, under Devices and agents here and in the apps' settings.</li>
</ul>`;
}

/** An earlier connection of the same app, which this one can take the place of. */
function replaceField(connected: Device[], replaces: string | undefined): Html | "" {
  const [only] = connected;
  if (!only) return "";
  if (connected.length === 1) {
    return checkbox({ id: "replaces", name: "replaces", value: only.id, checked: replaces === only.id, label: `End its earlier connection, “${only.name}” of ${fullTime(only.createdAt)}` });
  }
  return selectField({
    id: "replaces",
    name: "replaces",
    label: "Earlier connection to end",
    options: [["", "None, keep them all"], ...connected.map((device): [string, string] => [device.id, `${device.name}, ${fullTime(device.createdAt)}`])],
    value: replaces ?? "",
  });
}

/**
 * Allowed: back to the app with the code, by itself. The link is for a browser that doesn't go on by itself. `signedOut`:
 * the app answers at this same host name, so this browser's sign-in was ended first.
 */
export function allowedPage(view: View, redirect: string, signedOut: boolean): Html {
  const to = placeOf(redirect);
  return page(view, {
    title: "Allowed",
    signedIn: false,
    narrow: true,
    refresh: redirect,
    body: html`${pageHead(view, { title: "Allowed", lede: `Going back to ${to} to finish.` })}
<div class="actions"><a class="button primary large" href="${redirect}" rel="noreferrer">Go back to ${to}</a></div>
<p class="prose">You find it under <a href="${href(view, "/devices")}">Devices and agents</a>, with what it reads.</p>
${signedOut ? html`<p class="note">You are signed out in this browser now. The app answers at the same address as this page, so your browser would have handed it your sign-in as well.</p>` : ""}`,
  });
}

/**
 * Said no, or asked for something this server doesn't do (`problem`). Nothing goes anywhere until the person does, and
 * without an address (`redirect` null) not then either.
 */
export function notConnectedPage(view: View, redirect: string | null, problem?: string): Html {
  return page(view, {
    title: "Not connected",
    signedIn: false,
    narrow: true,
    body: html`${pageHead(view, {
      title: "Not connected",
      lede: `Nothing was let in. You can close this page${redirect === null ? ", and stop waiting in the app" : ""}.`,
    })}
${problem ? alert(view, "error", problem) : ""}
${redirect === null ? "" : html`<div class="actions"><a class="button large" href="${redirect}" rel="noreferrer">Go back to ${placeOf(redirect)}</a></div>`}`,
  });
}

/** Where an address leads, for a person: its host, or an app on this computer. */
function placeOf(address: string): string {
  const url = new URL(address);
  return isLocalHost(url.hostname) ? "the app on this computer" : url.host;
}
