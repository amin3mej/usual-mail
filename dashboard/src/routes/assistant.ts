// The page an assistant's sign-in sends a person to (docs/contract-agents.md, "Connecting an assistant"): it shows what the
// server found out about the app and takes the answer. The server checks the request both times; nothing is kept here.
import { AGENT_SIGN_IN_PATHS } from "@usualmail/core";
import type { Hono } from "hono";
import { messageOf, statusOf, text, type Deps, type Env } from "../http/context.ts";
import { allowedPage, connectPage, notConnectedPage, SIGN_IN_LEVELS, type Said } from "../pages/assistant.ts";
import { errorPage } from "../pages/errors.ts";
import { levelsFrom } from "../view/levels.ts";
import { attempt, callerOf, formOf, render, viewOf, type Ctx } from "./shared.ts";

/** Whether this path of the dashboard's is the page itself. */
export const isAssistantPage = (path: string): boolean => path.split("?")[0] === AGENT_SIGN_IN_PATHS.authorize;

/** The parameters of an address's query by name, or null when one is there twice: then there is no telling which counts. */
function parametersOf(query: string): Record<string, string> | null {
  const all = [...new URLSearchParams(query)];
  const byName = new Map(all);
  return byName.size === all.length ? Object.fromEntries(byName) : null;
}

export function assistantRoutes(app: Hono<Env>, deps: Deps): void {
  const { service } = deps;

  const cannot = (c: Ctx, words: string, status: Parameters<typeof render>[2] = 400) =>
    render(c, errorPage(viewOf(c), false, "This can't be connected", words), status);
  const twice = "This address says something twice, so there is no telling what was meant. Start again from the assistant.";

  /** Asks the question, or says why it can't be asked. */
  async function ask(c: Ctx, request: string, again?: { said: Said; error: string; status: Parameters<typeof render>[2] }): Promise<Response> {
    const query = parametersOf(request);
    if (!query) return cannot(c, twice);
    const asked = await attempt(() => service.agentSignIn(callerOf(c), { query }));
    if (!asked.ok) return cannot(c, messageOf(asked.error), statusOf(asked.error));
    if ("redirect" in asked.value) return render(c, notConnectedPage(viewOf(c), asked.value.redirect, asked.value.refused), 400);
    const { app: from, connected } = asked.value;
    // The one there is, since it most often stopped working or is being set up again; of several nobody knows which.
    const said = again?.said ?? { name: from.name, levels: {}, replaces: connected.length === 1 ? connected[0]!.id : undefined };
    return render(c, connectPage(viewOf(c), asked.value, await service.listInboxes(callerOf(c)), request, said, again?.error), again?.status);
  }

  app.get(AGENT_SIGN_IN_PATHS.authorize, (c) => ask(c, new URL(c.req.url).search.slice(1)));

  app.post(AGENT_SIGN_IN_PATHS.authorize, async (c) => {
    const form = formOf(c);
    const caller = callerOf(c);
    const request = text(form, "request");
    const query = parametersOf(request);
    if (!query) return cannot(c, twice);
    if (text(form, "answer") !== "allow") {
      const denied = await attempt(() => service.answerAgentSignIn(caller, { query }, { allow: false }));
      return denied.ok ? render(c, notConnectedPage(viewOf(c), denied.value.redirect)) : cannot(c, messageOf(denied.error), statusOf(denied.error));
    }
    const said: Said = {
      name: text(form, "name").trim().slice(0, 80),
      levels: levelsFrom(form, await service.listInboxes(caller), SIGN_IN_LEVELS),
      replaces: text(form, "replaces") || undefined,
    };
    const missing = Object.keys(said.levels).length === 0 ? "Choose what it may do in at least one inbox, or don't allow it." : said.name ? null : "Type a name for it.";
    if (missing) return ask(c, request, { said, error: missing, status: 400 });
    const { replaces, ...allowed } = said;
    const done = await attempt(() => service.answerAgentSignIn(caller, { query }, { allow: true, ...allowed, ...(replaces && { replaces }) }));
    if (!done.ok) return ask(c, request, { said, error: messageOf(done.error), status: statusOf(done.error) });
    return done.value.refused === undefined
      ? render(c, allowedPage(viewOf(c), done.value.redirect))
      : render(c, notConnectedPage(viewOf(c), done.value.redirect, done.value.refused), 400);
  });
}
