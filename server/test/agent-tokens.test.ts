// A signed-in assistant's tokens (docs/contract-agents.md, "Connecting an assistant"; src/oauth/tokens.ts): its code
// traded once for the first two, refresh tokens traded for the next, answers that got lost, two asking at once, a token
// somebody else holds, what ends a connection, and that the tokens work for the chat connector alone.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import type { Device, Inbox } from "@usualmail/core";
import { eq } from "drizzle-orm";
import { agentTokens, devices } from "../src/db/index.ts";
import { MailServer } from "../src/service/server.ts";
import { CODE_TTL_MS } from "../src/oauth/sign-in.ts";
import { ACCESS_PREFIX, ACCESS_TTL_MS, REFRESH_PREFIX, REFRESH_TTL_MS, TokenRefused, type TokenAnswer } from "../src/oauth/tokens.ts";
import { sha256 } from "../src/util.ts";
import { allow, CLIENT, codeForm, DESK_BACK, DESK_CLIENT, form, onTheWeb, ORIGIN, proofKey, refreshForm, signedIn } from "./assistant.ts";
import { DAY, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

const MINUTE = 60_000;
let t: TestServer;
let box: Inbox;
beforeEach(async () => {
  t = await makeServer();
  box = (await t.connect({ address: "me@tokens.example", agentAccess: true })).inbox;
  onTheWeb(t);
});
afterEach(() => t.close());

const refuses = (code: string, words: RegExp = /./) => (error: unknown) => {
  assert.ok(error instanceof TokenRefused, String(error));
  assert.equal(error.code, code, error.message);
  assert.match(error.message, words);
  return true;
};
const read = () => ({ levels: { [box.id]: "read" as const } });
const refresh = (tokens: Pick<TokenAnswer, "refresh_token">) => t.server.tradeAgentToken(refreshForm(tokens.refresh_token));
const works = async (tokens: Pick<TokenAnswer, "access_token">): Promise<boolean> => (await t.server.authenticateConnector(tokens.access_token)) !== null;
const agents = async (): Promise<Device[]> => (await t.server.listDevices(t.person)).filter((device) => device.kind === "agent");

describe("a code", () => {
  test("is traded for an hour's access token and a refresh token, and only then is the agent there", async () => {
    const code = await allow(t, { levels: { [box.id]: "draft" }, name: "My Claude" });
    assert.deepEqual(await agents(), []);
    const tokens = await t.server.tradeAgentToken(await codeForm(code, { resource: `${ORIGIN}/mcp` }));
    assert.deepEqual({ ...tokens, access_token: "", refresh_token: "" }, { access_token: "", token_type: "Bearer", expires_in: 3_600, refresh_token: "" });
    assert.match(tokens.access_token, new RegExp(`^${ACCESS_PREFIX}[A-Za-z0-9_-]{43}$`));
    assert.match(tokens.refresh_token, new RegExp(`^${REFRESH_PREFIX}[A-Za-z0-9_-]{43}$`));
    const [agent] = await agents();
    assert.deepEqual([agent!.name, agent!.app, agent!.levels, agent!.inboxIds], ["My Claude", CLIENT, { [box.id]: "draft" }, [box.id]]);
    assert.deepEqual(await t.server.authenticateConnector(tokens.access_token), {
      actor: { kind: "agent", agentId: agent!.id, name: "My Claude" }, inboxIds: [box.id], levels: { [box.id]: "draft" },
    });
    // Only their hashes are kept, and no token of a device's own kind leads to it.
    const stored = JSON.stringify([await t.host.db.select().from(agentTokens), await t.host.db.select().from(devices)]);
    for (const token of [tokens.access_token, tokens.refresh_token, code]) assert.ok(!stored.includes(token));
    assert.ok(stored.includes(await sha256(tokens.access_token)));
  });

  test("is nobody's without the app, the address and the proof key it was asked with, and stays good for who has them", async () => {
    const code = await allow(t, read());
    for (const wrong of [
      { code: "umc_none" }, { client_id: DESK_CLIENT }, { redirect_uri: "https://assistant.example/other" }, { code_verifier: (await proofKey("two")).verifier },
    ]) {
      await assert.rejects(t.server.tradeAgentToken(await codeForm(code, wrong)), refuses("invalid_grant"), JSON.stringify(wrong));
    }
    await assert.rejects(t.server.tradeAgentToken(await codeForm(code, { resource: "https://other.example/mcp" })), refuses("invalid_target"));
    assert.ok((await t.server.tradeAgentToken(await codeForm(code, { redirect_uri: undefined }))).access_token);
  });

  test("is a code for one of the server's addresses, not for another of them", async () => {
    const code = await allow(t, read());
    onTheWeb(t, {}, "http://localhost:8787");
    await assert.rejects(t.server.tradeAgentToken(await codeForm(code, { resource: "http://localhost:8787/mcp" })), refuses("invalid_target", /for another address/));
    await assert.rejects(t.server.tradeAgentToken(await codeForm(code, { resource: `${ORIGIN}/mcp` })), refuses("invalid_target", /its own connector/));
    onTheWeb(t);
    assert.ok((await t.server.tradeAgentToken(await codeForm(code))).access_token);
  });

  test("works for five minutes", async () => {
    assert.equal(CODE_TTL_MS, 5 * 60_000);
    const [late, early] = [await allow(t, read()), await allow(t, read())];
    await t.tick(CODE_TTL_MS - 1);
    assert.ok((await t.server.tradeAgentToken(await codeForm(early))).access_token);
    await t.tick(1);
    await assert.rejects(t.server.tradeAgentToken(await codeForm(late)), refuses("invalid_grant", /has run out/));
  });

  test("used a second time, with its proof key, ends the connection it made; without it, nothing", async () => {
    const code = await allow(t, read());
    const tokens = await t.server.tradeAgentToken(await codeForm(code));
    // Whoever only saw the address the code was in can end nothing.
    await assert.rejects(t.server.tradeAgentToken(await codeForm(code, { code_verifier: (await proofKey("two")).verifier })), refuses("invalid_grant"));
    assert.equal(await works(tokens), true);
    await assert.rejects(t.server.tradeAgentToken(await codeForm(code)), refuses("invalid_grant", /used before/));
    assert.equal(await works(tokens), false);
    await assert.rejects(refresh(tokens), refuses("invalid_grant"));
    assert.deepEqual(await agents(), []);
    assert.ok(t.infos.some((line) => /connection was ended, since its code was used a second time/.test(line)));
  });

  test("used twice at the same moment makes one connection at most", async () => {
    const code = await allow(t, read());
    const both = await Promise.allSettled([t.server.tradeAgentToken(await codeForm(code)), t.server.tradeAgentToken(await codeForm(code))]);
    assert.deepEqual(both.map((one) => one.status).sort(), ["fulfilled", "rejected"]);
    assert.equal((await t.host.db.select().from(devices).where(eq(devices.kind, "agent"))).length, 1);
  });

  test("an inbox that was closed to agents is open to this one once it is there, and to no other; one removed since is left out", async () => {
    const closed = (await t.connect({ address: "closed@tokens.example" })).inbox;
    const gone = (await t.connect({ address: "gone@tokens.example" })).inbox;
    const waiting = await t.agent([closed.id], "Waiting");
    const isOpen = async () => (await t.server.listInboxes(t.person)).find((inbox) => inbox.id === closed.id)!.agentAccess;
    const code = await allow(t, { levels: { [closed.id]: "read", [gone.id]: "read" } });
    assert.equal(await isOpen(), false);
    await t.server.removeInbox(t.person, gone.id);
    const person = listen(t);
    const { access_token } = await t.server.tradeAgentToken(await codeForm(code));
    person.stop();
    assert.equal(await isOpen(), true);
    assert.ok(person.events.some((event) => event.type === "inbox.changed" && event.inbox.id === closed.id));
    const caller = (await t.server.authenticateConnector(access_token))!;
    assert.deepEqual(caller.levels, { [closed.id]: "read" });
    assert.deepEqual((await t.server.listInboxes(caller)).map((inbox) => inbox.id), [closed.id]);
    assert.deepEqual(await t.server.listInboxes((await t.server.authenticate(waiting.token))!), []);
  });
});

describe("a request for tokens", () => {
  test("says what is missing or not known", async () => {
    for (const name of ["code", "client_id", "code_verifier"]) {
      await assert.rejects(t.server.tradeAgentToken(await codeForm("umc_x", { [name]: undefined })), refuses("invalid_request", new RegExp(`^${name} is missing$`)));
    }
    await assert.rejects(t.server.tradeAgentToken(form({ grant_type: "refresh_token" })), refuses("invalid_request", /^refresh_token is missing$/));
    for (const grant_type of [undefined, "password", "client_credentials"]) await assert.rejects(t.server.tradeAgentToken(form({ grant_type })), refuses("unsupported_grant_type"));
    await assert.rejects(t.server.revokeAgentToken(form({})), refuses("invalid_request", /^token is missing$/));
  });

  test("is refused at an address no assistant can sign in at", async () => {
    const tokens = await signedIn(t, read());
    onTheWeb(t, {}, null);
    await assert.rejects(refresh(tokens), refuses("invalid_request", /at this address/));
    onTheWeb(t);
    assert.ok((await refresh(tokens)).access_token);
  });
});

describe("an access token", () => {
  test("works for an hour, for the connector and nothing else", async () => {
    const tokens = await signedIn(t, read());
    // REST and the dashboard ask this one.
    assert.equal(await t.server.authenticate(tokens.access_token), null);
    assert.equal(await t.server.authenticateConnector(tokens.refresh_token), null);
    assert.equal(await t.server.authenticateConnector(`${ACCESS_PREFIX}none`), null);
    // The connector takes a device's own token as before.
    const paired = await t.agent([box.id]);
    assert.deepEqual(await t.server.authenticateConnector(paired.token), paired.caller);
    await t.tick(ACCESS_TTL_MS - 1);
    assert.equal(await works(tokens), true);
    await t.tick(1);
    assert.equal(await works(tokens), false);
  });

  test("stands for the agent as it is now, and says when it was last here", async () => {
    const tokens = await signedIn(t, read());
    await t.server.updateDevice(t.person, tokens.id, { levels: { [box.id]: "act" } });
    await t.tick(2 * MINUTE);
    assert.deepEqual((await t.server.authenticateConnector(tokens.access_token))!.levels, { [box.id]: "act" });
    assert.equal((await agents())[0]!.lastSeenAt, "2026-11-16T09:32:00Z");
  });
});

describe("a refresh token", () => {
  test("is traded for the next two, for ninety days from each", async () => {
    let tokens: TokenAnswer = await signedIn(t, read());
    for (let n = 0; n < 4; n++) {
      await t.tick(REFRESH_TTL_MS - 1);
      const next = await refresh(tokens);
      assert.notEqual(next.refresh_token, tokens.refresh_token);
      assert.equal(await works(next), true);
      tokens = next;
    }
    await t.tick(REFRESH_TTL_MS);
    await assert.rejects(refresh(tokens), refuses("invalid_grant", /has run out/));
  });

  test("is the app's own", async () => {
    const tokens = await signedIn(t, read());
    await assert.rejects(t.server.tradeAgentToken(refreshForm(tokens.refresh_token, { client_id: DESK_CLIENT })), refuses("invalid_grant"));
    await assert.rejects(t.server.tradeAgentToken(refreshForm(tokens.access_token)), refuses("invalid_grant"));
    await assert.rejects(t.server.tradeAgentToken(refreshForm("umr_none")), refuses("invalid_grant"));
    assert.ok((await t.server.tradeAgentToken(refreshForm(tokens.refresh_token, { client_id: undefined }))).access_token);
  });

  test("works again while its answer may have been lost: until the next one is used", async () => {
    const first = await signedIn(t, read());
    await refresh(first); // The answer never arrives.
    await t.tick(10 * MINUTE);
    const second = await refresh(first);
    await t.tick(10 * MINUTE);
    const third = await refresh(second);
    assert.equal(await works(third), true);
    await assert.rejects(refresh(first), refuses("invalid_grant", /used again, so the connection has ended/));
    assert.equal(await works(third), false);
    assert.deepEqual(await agents(), []);
  });

  test("the lost one ends as well once its later twin is used, so whoever found it ends the connection", async () => {
    const first = await signedIn(t, read());
    const lost = await refresh(first);
    await t.tick(10 * MINUTE);
    const second = await refresh(first);
    await refresh(second);
    await assert.rejects(refresh(lost), refuses("invalid_grant", /has ended/));
    assert.deepEqual(await agents(), []);
    assert.ok(t.infos.some((line) => /a refresh token came back that a later one had ended/.test(line)));
  });

  test("traded twice within a minute is one app asking twice at once: both lines go on", async () => {
    const first = await signedIn(t, read());
    const one = await refresh(first);
    await t.tick(MINUTE);
    const two = await refresh(first);
    await t.tick(DAY);
    const oneNext = await refresh(one);
    const twoNext = await refresh(two);
    assert.equal(await works(oneNext), true);
    assert.equal(await works(twoNext), true);
    assert.ok(await refresh(oneNext));
    assert.ok(await refresh(twoNext));
    assert.equal((await agents()).length, 1);
  });

  test("a minute counts from the first, so asking again and again doesn't stretch it", async () => {
    const first = await signedIn(t, read());
    const one = await refresh(first);
    await t.tick(50_000);
    await refresh(first);
    await t.tick(50_000);
    const late = await refresh(first);
    await refresh(one);
    await assert.rejects(refresh(late), refuses("invalid_grant", /has ended/));
    assert.deepEqual(await agents(), []);
  });

  test("somebody who stole one is out as soon as both have used it", async () => {
    // The thief trades the stolen token and uses what they got; the app comes with the same one later.
    const app = await signedIn(t, read());
    const thief = await refresh(app);
    await t.tick(30 * MINUTE);
    await refresh(thief);
    await assert.rejects(refresh(app), refuses("invalid_grant", /has ended/));
    assert.equal(await works(thief), false);
  });

  test("trading drops what has run out, so the table stays small", async () => {
    let tokens: TokenAnswer = await signedIn(t, read());
    for (let n = 0; n < 30; n++) {
      await t.tick(2 * ACCESS_TTL_MS);
      tokens = await refresh(tokens);
    }
    const rows = await t.host.db.select().from(agentTokens);
    assert.equal(rows.filter((row) => row.kind === "access").length, 1);
    assert.equal(rows.filter((row) => row.kind === "refresh").length, 31);
    // Those of ninety days ago go too.
    await t.tick(REFRESH_TTL_MS - 1);
    await refresh(tokens);
    assert.ok((await t.host.db.select().from(agentTokens)).length <= 5);
  });
});

describe("the end", () => {
  test("a person removes the assistant: its tokens are gone at once", async () => {
    const tokens = await signedIn(t, read());
    await t.server.revokeDevice(t.person, tokens.id);
    assert.equal(await works(tokens), false);
    await assert.rejects(refresh(tokens), refuses("invalid_grant", /was removed/));
    assert.equal((await t.host.db.select().from(agentTokens)).length, 0);
  });

  test("nor do they work when a server of an older version removed it, which knows no such tokens", async () => {
    const tokens = await signedIn(t, read());
    await t.host.db.update(devices).set({ revokedAt: t.clock.now() }).where(eq(devices.id, tokens.id));
    assert.equal((await t.host.db.select().from(agentTokens)).length, 2);
    assert.equal(await works(tokens), false);
    await assert.rejects(refresh(tokens), refuses("invalid_grant", /was removed/));
  });

  test("the app ends it itself with its refresh token; with an access token only that one", async () => {
    const tokens = await signedIn(t, read());
    await t.server.revokeAgentToken(form({ token: tokens.access_token }));
    assert.equal(await works(tokens), false);
    const next = await refresh(tokens);
    await t.server.revokeAgentToken(form({ token: "umr_none", token_type_hint: "refresh_token" }));
    assert.equal(await works(next), true);
    await t.server.revokeAgentToken(form({ token: next.refresh_token }));
    assert.equal(await works(next), false);
    assert.deepEqual(await agents(), []);
  });

  test("a new connection that replaces an earlier one ends it once it is in use, not before", async () => {
    const old = await signedIn(t, { ...read(), name: "Old" });
    const code = await allow(t, { ...read(), name: "New", replaces: old.id });
    assert.equal(await works(old), true);
    const tokens = await t.server.tradeAgentToken(await codeForm(code));
    assert.equal(await works(old), false);
    assert.equal(await works(tokens), true);
    assert.deepEqual((await agents()).map((agent) => agent.name), ["New"]);
  });

  test("an assistant that didn't come back for ninety days is gone from the list, and at a start; a paired agent never is", async () => {
    await signedIn(t, { ...read(), name: "Away" });
    const back = await signedIn(t, { ...read(), name: "Back", query: { client_id: DESK_CLIENT, redirect_uri: DESK_BACK } });
    await t.agent([box.id], "Paired");
    await t.tick(60 * DAY);
    await t.server.tradeAgentToken(refreshForm(back.refresh_token, { client_id: DESK_CLIENT }));
    await t.tick(30 * DAY);
    assert.deepEqual((await agents()).map((agent) => agent.name).sort(), ["Back", "Paired"]);
    await t.tick(61 * DAY);
    const next = await MailServer.create(t.host, { providers: t.providers, models: t.models });
    await next.start();
    const left = (await t.host.db.select().from(devices)).filter((device) => device.kind === "agent" && device.revokedAt === null);
    assert.deepEqual(left.map((device) => device.name), ["Paired"]);
    await next.stop();
  });
});

test("an assistant that may only read sees the mail and changes nothing", async () => {
  const { caller } = await signedIn(t, read());
  const thread = await t.receive(box, { from: KNOWN, subject: "Hello", text: "Hi" });
  assert.equal((await t.server.thread(caller, thread.id)).thread.subject, "Hello");
  await assert.rejects(t.server.act(caller, { threadIds: [thread.id], action: { kind: "done" } }), /may only read mail/);
  await assert.rejects(t.server.saveDraft(caller, { inboxId: box.id, to: [KNOWN], subject: "Hi", body: "Hi" }), /may only read mail/);
});
