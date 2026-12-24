// What an assistant's app asks the server for while it signs in, over HTTP (docs/contract-agents.md, "Connecting an
// assistant"; src/oauth/routes.ts, src/rest/mount.ts): the two documents, trading and ending tokens, and a whole sign-in
// by the Model Context Protocol's own client, with the connector and the dashboard mounted as the server mounts them.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import type { Inbox, InterfaceDeps } from "@usualmail/core";
import { ChatApp, connectBySigningIn } from "../../mcp/test/chat-app.ts";
import { checkInterfaces } from "../src/parts.ts";
import { parts } from "../src/node/parts.ts";
import { createApp } from "../src/rest/app.ts";
import { allow, BACK, CLIENT, codeForm, codeIn, onTheWeb, ORIGIN, refreshForm, signedIn } from "./assistant.ts";
import { HOUR, KNOWN, makeServer, type TestServer } from "./helpers.ts";

let t: TestServer;
let box: Inbox;
let app: ReturnType<typeof createApp>;
beforeEach(async () => {
  t = await makeServer();
  box = (await t.connect({ address: "me@routes.example", agentAccess: true })).inbox;
  onTheWeb(t);
  app = createApp(t.server, { scheduler: t.clock, log: t.host.log, interfaces: parts.interfaces });
});
afterEach(() => t.close());

// Bodies are checked field by field, so they are loosely typed here.
// eslint-disable-next-line @typescript-eslint/no-explicit-any
interface Answer { status: number; headers: Headers; body: any }
async function ask(path: string, init: RequestInit = {}): Promise<Answer> {
  const answer = await app.request(`${ORIGIN}${path}`, init);
  const text = await answer.text();
  return { status: answer.status, headers: answer.headers, body: answer.headers.get("content-type")?.includes("json") ? JSON.parse(text) : text };
}
const post = (path: string, body: URLSearchParams | string, headers: Record<string, string> = {}) =>
  ask(path, { method: "POST", body: String(body), headers: { "content-type": "application/x-www-form-urlencoded", ...headers } });
const bearer = (token: string) => ({ authorization: `Bearer ${token}` });
const INITIALIZE = { jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "raw", version: "1" } } };
const connector = (headers: Record<string, string> = {}) =>
  ask("/mcp", { method: "POST", body: JSON.stringify(INITIALIZE), headers: { "content-type": "application/json", accept: "application/json, text/event-stream", ...headers } });

describe("the documents", () => {
  const RESOURCE = "/.well-known/oauth-protected-resource";
  const SERVER = "/.well-known/oauth-authorization-server";

  test("say what the connector is, where to sign in, and what this server does, to anybody", async () => {
    const resource = await ask(`${RESOURCE}/mcp`);
    assert.equal(resource.status, 200);
    assert.deepEqual(resource.body, {
      resource: `${ORIGIN}/mcp`, authorization_servers: [ORIGIN], bearer_methods_supported: ["header"], resource_name: "Usual Mail",
    });
    assert.deepEqual((await ask(RESOURCE)).body, resource.body);
    const server = await ask(SERVER);
    assert.deepEqual(server.body, {
      issuer: ORIGIN,
      authorization_endpoint: `${ORIGIN}/oauth/authorize`,
      token_endpoint: `${ORIGIN}/oauth/token`,
      revocation_endpoint: `${ORIGIN}/oauth/revoke`,
      response_types_supported: ["code"],
      response_modes_supported: ["query"],
      grant_types_supported: ["authorization_code", "refresh_token"],
      token_endpoint_auth_methods_supported: ["none"],
      revocation_endpoint_auth_methods_supported: ["none"],
      code_challenge_methods_supported: ["S256"],
      client_id_metadata_document_supported: true,
      authorization_response_iss_parameter_supported: true,
    });
    // They follow the address the request reached the server at, so nothing in between may keep them.
    for (const answer of [resource, server]) assert.equal(answer.headers.get("cache-control"), "no-store");
    onTheWeb(t, {}, "http://localhost:8787");
    assert.equal((await ask(RESOURCE)).body.resource, "http://localhost:8787/mcp");
    assert.equal((await ask(SERVER)).body.token_endpoint, "http://localhost:8787/oauth/token");
  });

  test("are the only ones: whoever looks elsewhere is told so, not shown the dashboard's sign-in page", async () => {
    for (const path of ["/.well-known/openid-configuration", `${SERVER}/mcp`, "/.well-known/anything/else"]) {
      const answer = await ask(path);
      assert.deepEqual([answer.status, answer.body.error?.code], [404, "not_found"], path);
    }
  });

  test("aren't there where no assistant can sign in, nor are the tokens", async () => {
    const tokens = await signedIn(t, { levels: { [box.id]: "read" } });
    onTheWeb(t, {}, null);
    for (const path of [RESOURCE, `${RESOURCE}/mcp`, SERVER]) {
      const answer = await ask(path);
      assert.equal(answer.status, 404, path);
      assert.equal(answer.body.error.code, "not_found");
    }
    assert.deepEqual((await post("/oauth/token", refreshForm(tokens.refresh_token))).body, {
      error: "invalid_request", error_description: "No assistant can sign in at this address",
    });
    assert.equal((await connector()).headers.get("www-authenticate"), 'Bearer realm="usual-mail"');
  });

  test("come with the connector: a server without one has none of it", async () => {
    app = createApp(t.server, { scheduler: t.clock, log: t.host.log, interfaces: [] });
    for (const path of [RESOURCE, `${RESOURCE}/mcp`, SERVER]) assert.equal((await ask(path)).status, 404, path);
    assert.equal((await post("/oauth/token", "grant_type=refresh_token")).status, 404);
  });
});

describe("tokens over HTTP", () => {
  test("a code is traded for two, refreshed and ended, and nothing in between may keep the answers", async () => {
    const code = await allow(t, { levels: { [box.id]: "read" } });
    const first = await post("/oauth/token", await codeForm(code), { "content-type": "application/x-www-form-urlencoded; charset=UTF-8" });
    assert.equal(first.status, 200);
    assert.deepEqual(Object.keys(first.body).sort(), ["access_token", "expires_in", "refresh_token", "token_type"]);
    const next = await post("/oauth/token", refreshForm(first.body.refresh_token));
    assert.equal(next.status, 200);
    const ended = await post("/oauth/revoke", new URLSearchParams({ token: next.body.refresh_token }));
    assert.deepEqual([ended.status, ended.body], [200, {}]);
    const late = await post("/oauth/token", refreshForm(next.body.refresh_token));
    assert.equal(late.status, 400);
    assert.equal(late.body.error, "invalid_grant");
    assert.match(late.body.error_description, /A person can connect it again/);
    for (const answer of [first, next, ended, late]) {
      assert.equal(answer.headers.get("cache-control"), "no-store");
      assert.equal(answer.headers.get("pragma"), "no-cache");
    }
  });

  test("a request must be a form of at most 16 KB with each parameter once", async () => {
    const code = await allow(t, { levels: { [box.id]: "read" } });
    const good = await codeForm(code);
    const refused = async (answer: Promise<Answer>, words: RegExp) => {
      const { status, body } = await answer;
      assert.equal(status, 400);
      assert.equal(body.error, "invalid_request");
      assert.match(body.error_description, words);
    };
    await refused(post("/oauth/token", JSON.stringify(Object.fromEntries(good)), { "content-type": "application/json" }), /application\/x-www-form-urlencoded/);
    await refused(ask("/oauth/token", { method: "POST", body: new TextEncoder().encode(String(good)) }), /application\/x-www-form-urlencoded/);
    await refused(post("/oauth/token", `${good}&code=${code}`), /Each parameter may be sent once/);
    await refused(post("/oauth/token", `${good}&more=${"x".repeat(17_000)}`), /too large/);
    await refused(post("/oauth/revoke", ""), /token is missing/);
    // Nothing of that used the code up.
    assert.equal((await post("/oauth/token", good)).status, 200);
  });

  test("a fault of the server's own says nothing of itself, and is in the log", async () => {
    t.server.tradeAgentToken = () => Promise.reject(new Error("the disk at /secret is full"));
    const answer = await post("/oauth/token", refreshForm("umr_x"));
    assert.equal(answer.status, 500);
    assert.deepEqual(answer.body, { error: "server_error", error_description: "Something went wrong on the server" });
    assert.ok(t.errors.some((line) => /An assistant's sign-in failed/.test(line)), JSON.stringify(t.errors));
  });
});

describe("what a signed-in assistant's token opens", () => {
  test("the chat connector, and neither REST nor the dashboard", async () => {
    const { access_token, refresh_token } = await signedIn(t, { levels: { [box.id]: "read" } });
    assert.equal((await connector(bearer(access_token))).status, 200);
    assert.equal((await connector(bearer(refresh_token))).status, 401);
    for (const path of ["/v1/me", "/v1/inboxes", "/v1/home", "/v1/events"]) assert.equal((await ask(path, { headers: bearer(access_token) })).status, 401, path);
    const signIn = await ask("/sign-in", { method: "POST", body: new URLSearchParams({ token: access_token }), headers: { "content-type": "application/x-www-form-urlencoded", origin: ORIGIN } });
    assert.equal(signIn.headers.getSetCookie().some((cookie) => cookie.includes(access_token)), false);
    const visit = async (token: string) => (await ask("/", { headers: { cookie: `__Host-usual-mail-session=${token}` } })).status;
    assert.deepEqual([await visit(access_token), await visit(refresh_token), await visit(t.personToken)], [303, 303, 200]);
  });

  test("a request without a good one is told where to sign in", async () => {
    const at = `resource_metadata="${ORIGIN}/.well-known/oauth-protected-resource/mcp"`;
    assert.equal((await connector()).headers.get("www-authenticate"), `Bearer realm="usual-mail", ${at}`);
    const tokens = await signedIn(t, { levels: { [box.id]: "read" } });
    await t.tick(HOUR);
    const late = await connector(bearer(tokens.access_token));
    assert.equal(late.status, 401);
    assert.equal(late.headers.get("www-authenticate"), `Bearer realm="usual-mail", ${at}, error="invalid_token"`);
  });

  test("only the interface at the connector's path takes them, and only it is told where the document is", async () => {
    const seen: InterfaceDeps[] = [];
    const create = (deps: InterfaceDeps) => (seen.push(deps), async () => new Response("ok"));
    createApp(t.server, { scheduler: t.clock, log: t.host.log, interfaces: [{ basePath: "/mcp", create }, { basePath: "", create }, { basePath: "/other", create }] });
    const { access_token } = await signedIn(t, { levels: { [box.id]: "read" } });
    const taking = [];
    for (const deps of seen) if (await deps.authenticate(access_token)) taking.push(deps.basePath);
    assert.deepEqual(taking, ["/mcp"]);
    assert.deepEqual(seen.filter((deps) => deps.signInDocument).map((deps) => deps.basePath), ["/mcp"]);
    const own = seen.find((deps) => deps.basePath === "/mcp")!;
    assert.equal(own.signInDocument!(), `${ORIGIN}/.well-known/oauth-protected-resource/mcp`);
    onTheWeb(t, {}, null);
    assert.equal(own.signInDocument!(), null);
  });

  test("no interface can be mounted over where assistants sign in", () => {
    const create = () => async () => new Response("ok");
    for (const basePath of ["/oauth/token", "/oauth/revoke", "/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/mcp", "/.well-known/oauth-authorization-server"]) {
      assert.throws(() => checkInterfaces([{ basePath, create }]), /no interface can be mounted there/, basePath);
    }
  });
});

test("the Model Context Protocol's own client signs in, reads, refreshes by itself, and is out once a person removes it", async () => {
  await t.receive(box, { from: KNOWN, subject: "Lunch on Friday", text: "At noon?" });
  await t.receive(box, { from: { email: "no-reply@bank.example" }, subject: "Your sign-in code is 402913", text: "402913 is your code.", automated: true });
  const chat = new ChatApp(CLIENT, BACK);
  const fetch = async (input: string | URL, init?: RequestInit) => app.request(String(input), init);
  const client = await connectBySigningIn(chat, `${ORIGIN}/mcp`, fetch, async (page) => {
    // The person's side: the page the app sent them to asks the server who this is, and they choose.
    assert.equal(`${page.origin}${page.pathname}`, `${ORIGIN}/oauth/authorize`);
    const request = { query: Object.fromEntries(page.searchParams) };
    const asked = await t.server.agentSignIn(t.person, request);
    assert.ok("app" in asked);
    assert.equal(asked.app.host, "assistant.example");
    const done = await t.server.answerAgentSignIn(t.person, request, { allow: true, name: "Chat", levels: { [box.id]: "draft" } });
    assert.ok(codeIn(done));
    return done.redirect;
  });
  assert.deepEqual((await client.listTools()).tools.map((tool) => tool.name).sort(), [
    "delete_draft", "get_ai_status", "get_brief", "list_drafts", "list_handled", "list_inboxes", "list_rules", "list_threads", "read_thread", "search_threads", "write_draft",
  ]);
  const words = async (name: string, args: Record<string, unknown> = {}) => JSON.stringify((await client.callTool({ name, arguments: args })).content);
  const found = await words("search_threads", { q: "sign-in OR lunch" });
  assert.doesNotMatch(found, /402913/);
  assert.match(await words("search_threads", { q: "lunch" }), /Lunch on Friday/);
  assert.match(await words("search_threads", { q: "402913" }), /0 threads found/);

  // An hour later its access token has run out: the client trades its refresh token and goes on.
  await t.tick(HOUR);
  assert.match(await words("list_inboxes"), /1 inbox this agent may see/);
  assert.equal(chat.got.length, 2);
  assert.notEqual(chat.got[1]!.access_token, chat.got[0]!.access_token);
  assert.equal(chat.asked.length, 1, "nobody was asked again");

  // Removed: the next call is refused, and the app can only ask the person again.
  const [agent] = (await t.server.listDevices(t.person)).filter((device) => device.kind === "agent");
  assert.deepEqual([agent!.name, agent!.levels], ["Chat", { [box.id]: "draft" }]);
  await t.server.revokeDevice(t.person, agent!.id);
  await assert.rejects(client.callTool({ name: "list_inboxes", arguments: {} }));
  assert.equal(chat.asked.length, 2);
  const log = await t.server.agentLog(t.person, agent!.id, {});
  assert.deepEqual(log.items.map((entry) => [entry.kind, entry.words]), [
    ["searched", "402913"], ["searched", "lunch"], ["searched", "sign-in OR lunch"],
  ]);
});
