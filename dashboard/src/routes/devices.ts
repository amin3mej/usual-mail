// Routes for devices and agents: the list, pairing codes for an app or an agent, one agent with what it may do and what it
// did, and removing one.
import { AGENT_LEVELS } from "@usualmail/core";
import type { Hono } from "hono";
import { clearSession, cookieScope } from "../http/session.ts";
import { serverAddress } from "../http/address.ts";
import { messageOf, safePath, statusOf, text, type Deps, type Env } from "../http/context.ts";
import { agentPage, agentPath } from "../pages/agent.ts";
import { devicesPage, pairingCodePage, type DevicesPageOptions } from "../pages/devices.ts";
import { levelsFrom } from "../view/levels.ts";
import { attempt, callerOf, doneOf, formOf, go, render, viewOf, type Ctx } from "./shared.ts";

/** How much of an agent's log a page shows. */
const LOG_PAGE = 50;

export function deviceRoutes(app: Hono<Env>, deps: Deps): void {
  const { service } = deps;

  const addressOf = (c: Ctx) => serverAddress(c.req.raw, deps.where);

  async function showDevices(c: Ctx, o: DevicesPageOptions = {}, status: Parameters<typeof render>[2] = 200) {
    const caller = callerOf(c);
    const [devices, inboxes, info] = await Promise.all([service.listDevices(caller), service.listInboxes(caller), service.info()]);
    return render(c, devicesPage(viewOf(c), { devices, inboxes, ownId: c.get("deviceId"), address: addressOf(c), connect: info.agents?.connect }, o), status);
  }

  /** An agent, or one that was removed, which only its log knows. Anything else is `not_found`: the page that says so. */
  async function showAgent(c: Ctx, id: string, o: Parameters<typeof agentPage>[2] = {}, status: Parameters<typeof render>[2] = 200) {
    const caller = callerOf(c);
    const cursor = c.req.query("cursor") || undefined;
    const [log, devices, inboxes] = await Promise.all([
      service.agentLog(caller, id, { limit: LOG_PAGE, ...(cursor && { cursor }) }),
      service.listDevices(caller),
      service.listInboxes(caller),
    ]);
    const agent = devices.find((device) => device.id === id);
    return render(c, agentPage(viewOf(c), { id, agent, inboxes, log, ...(cursor && { cursor }) }, o), status);
  }

  app.get("/devices", (c) => showDevices(c, { done: doneOf(c) }));

  // The code is shown in the answer to the form, never put in a URL, and the page is not cached.
  app.post("/devices/pair-app", async (c) => {
    const outcome = await attempt(() => service.createPairingCode(callerOf(c), { kind: "person" }));
    if (!outcome.ok) return showDevices(c, { error: messageOf(outcome.error) }, statusOf(outcome.error));
    return render(c, pairingCodePage(viewOf(c), outcome.value, addressOf(c)));
  });

  app.post("/devices/pair-agent", async (c) => {
    const caller = callerOf(c);
    const all = await service.listInboxes(caller);
    const levels = levelsFrom(formOf(c), all, AGENT_LEVELS);
    const inboxes = all.filter((inbox) => levels[inbox.id]);
    if (!inboxes.length) return showDevices(c, { error: "Choose what the agent may do in at least one inbox." }, 400);
    const outcome = await attempt(() => service.createPairingCode(caller, { kind: "agent", inboxIds: inboxes.map((inbox) => inbox.id), levels }));
    if (!outcome.ok) return showDevices(c, { error: messageOf(outcome.error), chosen: levels }, statusOf(outcome.error));
    return render(c, pairingCodePage(viewOf(c), outcome.value, addressOf(c), { inboxes, levels }));
  });

  app.get("/devices/:id", (c) => showAgent(c, c.req.param("id"), { done: doneOf(c) }));

  app.post("/devices/:id/access", async (c) => {
    const id = c.req.param("id");
    const caller = callerOf(c);
    const levels = levelsFrom(formOf(c), await service.listInboxes(caller), AGENT_LEVELS);
    const outcome = await attempt(() => service.updateDevice(caller, id, { levels }));
    if (!outcome.ok) return showAgent(c, id, { error: messageOf(outcome.error), levels }, statusOf(outcome.error));
    return go(c, deps, agentPath(id), "access-saved");
  });

  app.post("/devices/:id/revoke", async (c) => {
    const id = c.req.param("id");
    const outcome = await attempt(() => service.revokeDevice(callerOf(c), id));
    if (!outcome.ok) return showDevices(c, { error: messageOf(outcome.error) }, statusOf(outcome.error));
    if (id === c.get("deviceId")) {
      clearSession(c, cookieScope(c.req.raw, deps.base));
      return go(c, deps, "/sign-in", "signed-out");
    }
    return go(c, deps, safePath(text(formOf(c), "return"), "/devices"), "revoked");
  });
}
