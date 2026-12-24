// An assistant that signs in, on Cloudflare (docs/contract-agents.md, "Connecting an assistant"): the whole way in workerd
// by the Model Context Protocol's own client, with the person on the dashboard's page. The app's document is read through
// the Worker's own fetches, the front Worker hands its tokens to the connector alone, and all of it is there after the
// object starts again.

import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import { plainMessage } from "../../../mail/src/testing/index.ts";
import { ChatApp, connectBySigningIn } from "../../../mcp/test/chat-app.ts";
import { ADDRESS, BASE, connectGmail, startServer, until, type Answer, type TestServer } from "./harness.ts";
import { FakeWeb, serve } from "./web-hosts.ts";

const CLIENT = "https://assistant.example/client.json";
const BACK = "https://assistant.example/callback";

let server: TestServer;
let token = "";
let inboxId = "";
const web = new FakeWeb().host("assistant.example", serve(
  JSON.stringify({ client_id: CLIENT, client_name: "Assistant", redirect_uris: [BACK], token_endpoint_auth_method: "none" }), "application/json",
));
const chat = new ChatApp(CLIENT, BACK);
let client: Awaited<ReturnType<typeof connectBySigningIn>>;

before(async () => {
  server = await startServer({ web: web.handle, bindings: { USUAL_MAIL_PUBLIC_URL: BASE } });
  token = (await server.pair()).token;
  await server.fake.deliver(plainMessage({ from: "Ann <ann@people.example>", to: ADDRESS, subject: "Lunch on Friday", body: "At noon?" }).raw);
  await server.fake.deliver(plainMessage({ from: "Bank <no-reply@bank.example>", to: ADDRESS, subject: "Your sign-in code is 402913", body: "402913 is your code." }).raw);
  inboxId = (await connectGmail(server, token)).id;
  await until("the first sync", async () => (await server.call("GET", "/v1/inboxes", undefined, token)).body[0]?.status === "ok");
});
after(async () => {
  await client?.close();
  await server?.stop();
});

/** The app's requests, to the Worker. */
const fetchWorker = async (input: string | URL, init: RequestInit = {}): Promise<Response> => {
  const answer = await server.mf.dispatchFetch(String(input), init as never);
  return new Response(answer.body && (await answer.arrayBuffer()), { status: answer.status, headers: Object.fromEntries(answer.headers) });
};
const signedIn = (session: string) => ({ cookie: `__Host-usual-mail-session=${session}` });
const field = (page: Answer, name: string) => new RegExp(`name="${name}" value="([^"]*)"`).exec(page.body)![1]!.replaceAll("&amp;", "&");
const goesTo = (page: Answer) => /<meta http-equiv="refresh" content="0; url=([^"]*)">/.exec(page.body)?.[1]?.replaceAll("&amp;", "&");
const words = async (name: string, args: Record<string, unknown> = {}) => JSON.stringify((await client.callTool({ name, arguments: args })).content);

test("it can sign in at the server's own addresses, each naming itself, and at no other", async () => {
  const resource = async (origin: string) => {
    const { status, body } = await server.call("GET", `${origin}/.well-known/oauth-protected-resource/mcp`);
    return [status, body.resource, body.authorization_servers?.[0]];
  };
  const workersDev = "https://usual-mail.someone.workers.dev";
  assert.deepEqual(await resource(BASE), [200, `${BASE}/mcp`, BASE]);
  assert.deepEqual(await resource(workersDev), [200, `${workersDev}/mcp`, workersDev]);
  assert.deepEqual(await resource("https://elsewhere.example"), [404, undefined, undefined]);
  // What the apps and the dashboard offer: the address the owner named, wherever it is asked.
  assert.equal((await server.call("GET", `${workersDev}/v1/info`, undefined, token)).body.agents.connect, `${BASE}/mcp`);
});

test("it signs in on the dashboard's page, though the object starts again while the person thinks", async () => {
  client = await connectBySigningIn(chat, `${BASE}/mcp`, fetchWorker, async (page) => {
    const path = `${page.pathname}${page.search}`;
    // The browser comes from the assistant's site, so without the session's cookie; then this site's own page asks again.
    const arrived = await server.call("GET", path);
    assert.equal(goesTo(arrived), `/sign-in?next=${encodeURIComponent(path)}`);
    assert.equal(web.seen("assistant.example").length, 0, "nothing is fetched for somebody unknown");

    const asked = await server.call("GET", path, undefined, undefined, signedIn(token));
    assert.equal(asked.status, 200, asked.body);
    assert.match(asked.body, /<h1>Connect Assistant\?<\/h1>/);
    assert.match(asked.body, /<dd>assistant\.example<\/dd>/);
    assert.equal(asked.headers.get("cross-origin-opener-policy"), "unsafe-none");
    assert.match(asked.headers.get("content-security-policy")!, /form-action 'self'/);

    await server.evict();
    const answer = new URLSearchParams({ _csrf: field(asked, "_csrf"), request: field(asked, "request"), name: field(asked, "name"), answer: "allow", [`level-${inboxId}`]: "read" });
    const allowed = await server.call("POST", "/oauth/authorize", answer.toString(), undefined, {
      ...signedIn(token), "content-type": "application/x-www-form-urlencoded", origin: BASE, "sec-fetch-site": "same-origin",
    });
    assert.equal(allowed.status, 200, allowed.body);
    await server.evict();
    return goesTo(allowed)!;
  });
  assert.deepEqual(web.seen("assistant.example").map((request) => [request.path, request.headers.cookie, request.headers.authorization]), [
    ["/client.json", undefined, undefined], ["/client.json", undefined, undefined],
  ], "read when it was asked and when it was answered");
  assert.deepEqual((await client.listTools()).tools.filter((tool) => /draft|decide|apply|update/.test(tool.name)).map((tool) => tool.name), ["list_drafts"]);
});

test("it reads the inbox it was given, which was closed to agents, and never a code", async () => {
  assert.equal((await server.call("GET", "/v1/inboxes", undefined, token)).body[0].agentAccess, true);
  assert.match(await words("search_threads", { q: "lunch" }), /Lunch on Friday/);
  assert.match(await words("search_threads", { q: "402913" }), /0 threads found/);
  const { items } = (await server.call("GET", "/v1/search?q=402913", undefined, token)).body;
  assert.deepEqual(items.map((thread: { keptFromAgents?: true }) => thread.keptFromAgents), [true], "the person sees it, and that it is kept");
});

test("its token opens the connector alone", async () => {
  const { access_token } = chat.got[0]!;
  const rest = await server.call("GET", "/v1/inboxes", undefined, access_token);
  assert.deepEqual([rest.status, rest.body.error.code], [401, "unauthorized"]);
  assert.match((await server.call("GET", "/devices", undefined, undefined, signedIn(access_token))).body, /<h1>Sign in<\/h1>/);
});

test("it is still connected after the object starts again, and out once the person removes it", async () => {
  await server.evict();
  assert.match(await words("search_threads", { q: "lunch" }), /Lunch on Friday/);
  const agent = (await server.call("GET", "/v1/devices", undefined, token)).body.find((device: { kind: string }) => device.kind === "agent");
  assert.deepEqual([agent.name, agent.app, agent.levels], ["Assistant", CLIENT, { [inboxId]: "read" }]);
  const log = (await server.call("GET", `/v1/devices/${agent.id}/log`, undefined, token)).body;
  assert.deepEqual(log.items.map((entry: { words: string; count: number }) => [entry.words, entry.count]).sort(), [["402913", 0], ["lunch", 1]]);

  assert.equal((await server.call("DELETE", `/v1/devices/${agent.id}`, undefined, token)).status, 204);
  await assert.rejects(client.callTool({ name: "list_inboxes", arguments: {} }));
  const refresh = new URLSearchParams({ grant_type: "refresh_token", refresh_token: chat.got.at(-1)!.refresh_token!, client_id: CLIENT });
  const refused = await server.call("POST", "/oauth/token", refresh.toString(), undefined, { "content-type": "application/x-www-form-urlencoded" });
  assert.deepEqual([refused.status, refused.body.error], [400, "invalid_grant"]);
});
