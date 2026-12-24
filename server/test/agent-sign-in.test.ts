// An assistant asks to be connected and a person answers (docs/contract-agents.md, "Connecting an assistant";
// src/oauth/app.ts, sign-in.ts): who the app is by its own document, where its answer may go, what a request must hold,
// what is said on the page and what goes back to the app, and what the person may answer.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { ServiceError, type AgentSignIn, type AgentSignInAnswer, type AgentSignInDone, type Inbox } from "@usualmail/core";
import { eq } from "drizzle-orm";
import { agentCodes, devices } from "../src/db/index.ts";
import { CODE_PREFIX, CODE_TTL_MS } from "../src/oauth/sign-in.ts";
import { sha256 } from "../src/util.ts";
import { allow, BACK, CLIENT, codeForm, codeIn, DESK_BACK, DESK_CLIENT, document, onTheWeb, ORIGIN, proofKey, query, signedIn, type Published } from "./assistant.ts";
import { makeServer, type TestServer } from "./helpers.ts";

let t: TestServer;
let box: Inbox;
beforeEach(async () => {
  t = await makeServer();
  box = (await t.connect({ address: "me@sign-in.example", agentAccess: true })).inbox;
});
afterEach(() => t.close());

const refuses = (code: string, words: RegExp) => (error: unknown) => {
  assert.ok(error instanceof ServiceError, String(error));
  assert.equal(error.code, code, error.message);
  assert.match(error.message, words);
  return true;
};
const ask = async (rest: Record<string, string | undefined> = {}) => t.server.agentSignIn(t.person, { query: await query(rest) });
const shown = async (rest: Record<string, string | undefined> = {}) => {
  const answer = await ask(rest);
  assert.ok("app" in answer, JSON.stringify(answer));
  return answer as AgentSignIn;
};
const answered = async (said: AgentSignInAnswer | object, rest: Record<string, string | undefined> = {}) =>
  t.server.answerAgentSignIn(t.person, { query: await query(rest) }, said as AgentSignInAnswer);
const yes = (rest: object = {}) => ({ allow: true, name: "Assistant", levels: { [box.id]: "read" }, ...rest });

describe("who the app is", () => {
  test("the document its client_id is the address of: its name, its host, and where the answer goes", async () => {
    const read = onTheWeb(t);
    assert.deepEqual(await shown(), { app: { id: CLIENT, name: "Assistant", host: "assistant.example", returnsTo: "assistant.example" }, connected: [] });
    assert.deepEqual(read, [CLIENT]);
  });

  test("the company by the host alone, never by the name", async () => {
    const claude = "https://claude.ai/oauth/mcp-oauth-client-metadata";
    const chatgpt = "https://chatgpt.com/oauth/client.json";
    const pretends = "https://claude.ai.assistant.example/client.json";
    onTheWeb(t, {
      [claude]: document(claude, "Claude", ["https://claude.ai/api/mcp/auth_callback"]),
      [chatgpt]: document(chatgpt, "ChatGPT", ["https://chatgpt.com/connector_platform_oauth_redirect"]),
      [pretends]: document(pretends, "Claude by Anthropic", [BACK]),
    });
    assert.equal((await shown({ client_id: claude, redirect_uri: "https://claude.ai/api/mcp/auth_callback" })).app.company, "Anthropic");
    assert.equal((await shown({ client_id: chatgpt, redirect_uri: "https://chatgpt.com/connector_platform_oauth_redirect" })).app.company, "OpenAI");
    const { app } = await shown({ client_id: pretends });
    assert.deepEqual([app.name, app.host, "company" in app], ["Claude by Anthropic", "claude.ai.assistant.example", false]);
  });

  test("a client_id that isn't the plain https address of a document is refused, and nothing is read", async () => {
    const read = onTheWeb(t);
    const odd = [
      "assistant", "http://assistant.example/client.json", "https://assistant.example", "https://assistant.example/", "https://ASSISTANT.example/client.json",
      "https://assistant.example:443/client.json", "https://assistant.example/a/../client.json", "https://me@assistant.example/client.json",
      "https://:pw@assistant.example/client.json",
      "https://assistant.example/client.json#x", "javascript:alert(1)", `https://assistant.example/${"x".repeat(2_100)}`,
    ];
    for (const id of odd) await assert.rejects(ask({ client_id: id }), refuses("invalid", /didn't say who it is/), id);
    assert.deepEqual(read, []);
  });

  test("a document that can't be read, isn't one, or is about another app is refused in words", async () => {
    const at = (name: string) => `https://assistant.example/${name}.json`;
    const wrong: Published = {
      [at("gone")]: new Error("the site answered 404"),
      [at("text")]: new TextEncoder().encode("Hello"),
      // Right but for one byte that is no text.
      [at("bytes")]: Uint8Array.from(new TextEncoder().encode(JSON.stringify(document(at("bytes"), "Assistant?", [BACK]))), (byte) => (byte === 0x3f ? 0xff : byte)),
      [at("other")]: document(CLIENT, "Assistant", [BACK]),
      [at("nameless")]: { client_id: at("nameless"), redirect_uris: [BACK] },
      [at("nowhere")]: document(at("nowhere"), "Assistant", []),
      [at("list")]: [document(at("list"), "Assistant", [BACK])],
    };
    onTheWeb(t, wrong);
    await assert.rejects(ask({ client_id: at("gone") }), refuses("invalid", /^Couldn't read what assistant\.example says about this app: the site answered 404\./));
    for (const name of ["text", "bytes", "other", "nameless", "nowhere", "list"]) {
      await assert.rejects(ask({ client_id: at(name) }), refuses("invalid", /isn't about this app/), name);
    }
  });

  test("its name is one short line that shows what it holds; without one, its host", async () => {
    const named = async (name: string) => {
      onTheWeb(t, { [CLIENT]: document(CLIENT, name, [BACK]) });
      return (await shown()).app.name;
    };
    assert.equal(await named("  My\n\tAssistant\u202e  \u0007 "), "My Assistant");
    assert.equal(await named("n".repeat(200)), "n".repeat(80));
    assert.equal(await named(" \u200b "), "assistant.example");
  });
});

describe("where the answer may go", () => {
  /** What no address may have, though the document names it so. */
  const never = ["https://me@assistant.example/cb", "https://:pw@assistant.example/cb", "https://assistant.example/cb#x", `https://assistant.example/${"x".repeat(2_100)}`];
  const redirects = [BACK, "https://assistant.example/second?a=1", "http://localhost/callback", "http://127.0.0.1:8080/cb", "https://localhost/secure", ...never];
  beforeEach(() => void onTheWeb(t, { [CLIENT]: document(CLIENT, "Assistant", redirects) }));

  test("to an https address its document names, letter by letter; the page says which host", async () => {
    assert.equal((await shown({ redirect_uri: "https://assistant.example/second?a=1" })).app.returnsTo, "assistant.example");
    for (const other of [
      "https://assistant.example/oauth/callback/", "https://assistant.example/oauth/callback?x=1", "https://assistant.example:8443/oauth/callback", "https://evil.example/oauth/callback",
      "http://assistant.example/oauth/callback", "https://ASSISTANT.example/oauth/callback", "https://me@assistant.example/oauth/callback", `${BACK}#x`, "assistant://callback", "nowhere", ...never,
    ]) {
      await assert.rejects(ask({ redirect_uri: other }), refuses("invalid", /doesn't say that this app's answers may go where it asks/), other);
    }
  });

  test("on the person's own computer to any port, with the name and path its document has", async () => {
    for (const fine of ["http://localhost:51820/callback", "http://localhost/callback", "http://127.0.0.1:9999/cb"]) {
      assert.equal((await shown({ redirect_uri: fine })).app.returnsTo, "localhost", fine);
    }
    for (const other of ["http://localhost:51820/other", "http://localhost:51820/callback?x=1", "http://127.0.0.1:51820/callback", "http://[::1]:80/callback", "http://192.168.1.5/callback", "http://localhost.evil.example/callback",
      "assistant://localhost/callback", "http://localhost:51820/secure"]) {
      await assert.rejects(ask({ redirect_uri: other }), refuses("invalid", /may go where it asks/), other);
    }
  });
});

describe("a request that can't be granted", () => {
  test("at an address no assistant can sign in at, or without an app or an address of its own, says so and sends nobody anywhere", async () => {
    const read = onTheWeb(t, {}, null);
    await assert.rejects(ask(), refuses("invalid", /can't be connected at this address/));
    onTheWeb(t);
    await assert.rejects(ask({ client_id: undefined }), refuses("invalid", /doesn't say which app it is/));
    await assert.rejects(ask({ redirect_uri: undefined }), refuses("invalid", /doesn't say which app it is/));
    assert.deepEqual(read, []);
    delete t.host.webDocument;
    await assert.rejects(ask(), refuses("invalid", /can't be connected at this address/));
  });

  test("once the app is known it is told, and the page says why, with the way back", async () => {
    onTheWeb(t);
    const { verifier } = await proofKey();
    const cases: Array<[Record<string, string | undefined>, error: string, words: RegExp]> = [
      [{ response_type: undefined }, "unsupported_response_type", /response_type=code/],
      [{ response_type: "token" }, "unsupported_response_type", /response_type=code/],
      [{ code_challenge: undefined }, "invalid_request", /PKCE with S256/],
      [{ code_challenge: "short" }, "invalid_request", /PKCE with S256/],
      [{ code_challenge_method: undefined }, "invalid_request", /PKCE with S256/],
      [{ code_challenge: verifier, code_challenge_method: "plain" }, "invalid_request", /PKCE with S256/],
      [{ resource: "https://other.example/mcp" }, "invalid_target", /another address than this server's connector, https:\/\/mail\.example\/mcp/],
      [{ resource: `${ORIGIN}/mcp/` }, "invalid_target", /another address/],
      [{ resource: ORIGIN }, "invalid_target", /another address/],
    ];
    for (const [rest, error, words] of cases) {
      for (const answer of [await ask(rest), await answered(yes(), rest)] as AgentSignInDone[]) {
        assert.match(answer.refused ?? "", words, JSON.stringify(rest));
        const back = new URL(answer.redirect);
        assert.equal(`${back.origin}${back.pathname}`, BACK);
        assert.deepEqual(Object.fromEntries(back.searchParams), { error, error_description: answer.refused, state: "state-1", iss: ORIGIN });
      }
    }
    assert.equal((await t.host.db.select().from(agentCodes)).length, 0);
  });

  test("only a person sees it or answers", async () => {
    onTheWeb(t);
    const { caller } = await t.agent([box.id]);
    await assert.rejects(t.server.agentSignIn(caller, { query: await query() }), refuses("needs_person", /Only a person can connect an assistant/));
    await assert.rejects(t.server.answerAgentSignIn(caller, { query: await query() }, yes() as AgentSignInAnswer), refuses("needs_person", /Only a person can connect an assistant/));
  });

  test("a request with too much in it is refused before anything is read", async () => {
    const read = onTheWeb(t);
    await assert.rejects(ask({ state: "x".repeat(5_000) }), refuses("invalid", /Request/));
    await assert.rejects(ask(Object.fromEntries(Array.from({ length: 60 }, (_, n) => [`p${n}`, "1"]))), refuses("invalid", /At most 50 parameters/));
    assert.deepEqual(read, []);
  });
});

describe("the answer", () => {
  beforeEach(() => void onTheWeb(t));

  test("no goes back to the app and leaves nothing here", async () => {
    const { redirect, refused } = await answered({ allow: false });
    assert.equal(refused, undefined);
    assert.deepEqual(Object.fromEntries(new URL(redirect).searchParams), { error: "access_denied", error_description: "The person said no.", state: "state-1", iss: ORIGIN });
    assert.equal((await t.host.db.select().from(agentCodes)).length, 0);
  });

  test("yes gives the app a code, kept only as its hash; no agent is there until it is traded", async () => {
    const before = (await t.host.db.select().from(devices)).length;
    const { redirect } = await answered(yes());
    const back = new URL(redirect);
    assert.deepEqual([...back.searchParams.keys()].sort(), ["code", "iss", "state"]);
    const code = back.searchParams.get("code")!;
    assert.match(code, new RegExp(`^${CODE_PREFIX}[A-Za-z0-9_-]{43}$`));
    const rows = await t.host.db.select().from(agentCodes);
    assert.equal(rows.length, 1);
    assert.equal(rows[0]!.codeHash, await sha256(code));
    assert.doesNotMatch(JSON.stringify(rows), new RegExp(code));
    assert.equal(rows[0]!.expiresAt, t.clock.now() + CODE_TTL_MS);
    assert.equal((await t.host.db.select().from(devices)).length, before);
  });

  test("the app's own parameters stay in its address, and an app that sent no state gets none", async () => {
    const own = "https://assistant.example/oauth/callback?tab=2&code=old";
    onTheWeb(t, { [CLIENT]: document(CLIENT, "Assistant", [own]) });
    const { redirect } = await answered(yes(), { redirect_uri: own, state: undefined });
    const { searchParams } = new URL(redirect);
    assert.equal(searchParams.get("tab"), "2");
    assert.equal(searchParams.getAll("code").length, 1);
    assert.notEqual(searchParams.get("code"), "old");
    assert.equal(searchParams.has("state"), false);
  });

  test("a resource may be left out, as by an app that knows only this server's address", async () => {
    assert.ok(codeIn(await answered(yes(), { resource: undefined })));
  });

  test("needs an inbox that is here, a level it may give, a name, and a connection of the same app to replace", async () => {
    await assert.rejects(answered(yes({ levels: {} })), refuses("invalid", /Choose at least one inbox/));
    await assert.rejects(answered(yes({ levels: { inb_none: "read" } })), refuses("invalid", /No such inbox: inb_none/));
    await assert.rejects(answered(yes({ levels: { [box.id]: "act" } })), refuses("invalid", /may read, or read and draft/));
    await assert.rejects(answered(yes({ name: " " })), refuses("invalid", /name/));
    const paired = await t.agent([box.id]);
    await assert.rejects(answered(yes({ replaces: (paired.caller.actor as { agentId: string }).agentId })), refuses("invalid", /isn't one of this app's/));
    const other = await signedIn(t, { levels: { [box.id]: "read" }, query: { client_id: DESK_CLIENT, redirect_uri: DESK_BACK } });
    await assert.rejects(answered(yes({ replaces: other.id })), refuses("invalid", /isn't one of this app's/));
    assert.ok(codeIn(await answered(yes({ replaces: other.id }), { client_id: DESK_CLIENT, redirect_uri: DESK_BACK })));
  });

  test("the page is told of this app's earlier connections, the oldest first, and of nobody else's", async () => {
    await t.agent([box.id]);
    const first = await signedIn(t, { levels: { [box.id]: "read" }, name: "First" });
    await t.tick(1_000);
    const second = await signedIn(t, { levels: { [box.id]: "draft" }, name: "Second" });
    await signedIn(t, { levels: { [box.id]: "read" }, query: { client_id: DESK_CLIENT, redirect_uri: DESK_BACK } });
    const { connected } = await shown();
    assert.deepEqual(connected.map((device) => [device.id, device.name, device.app, device.levels]), [
      [first.id, "First", CLIENT, { [box.id]: "read" }], [second.id, "Second", CLIENT, { [box.id]: "draft" }],
    ]);
    // By when they were connected, not by when they were written.
    await t.host.db.update(devices).set({ createdAt: t.clock.now() + 1 }).where(eq(devices.id, first.id));
    assert.deepEqual((await shown()).connected.map((device) => device.name), ["Second", "First"]);
    await t.server.revokeDevice(t.person, first.id);
    assert.deepEqual((await shown()).connected.map((device) => device.name), ["Second"]);
  });

  test("codes that ran out go when the next is made", async () => {
    await allow(t, { levels: { [box.id]: "read" } });
    await t.tick(CODE_TTL_MS + 1);
    const code = await allow(t, { levels: { [box.id]: "read" } });
    const rows = await t.host.db.select().from(agentCodes);
    assert.deepEqual(rows.map((row) => row.codeHash), [await sha256(code)]);
    assert.ok((await t.server.tradeAgentToken(await codeForm(code))).access_token);
  });
});

test("the server says where an assistant is connected: the public address, else the one the request came to, else nowhere", async () => {
  assert.deepEqual((await t.server.info()).agents, {});
  onTheWeb(t, {}, "http://localhost:8787");
  assert.deepEqual((await t.server.info()).agents, { connect: "http://localhost:8787/mcp" });
  t.host.publicOrigin = "https://mail.example";
  assert.deepEqual((await t.server.info()).agents, { connect: "https://mail.example/mcp" });
  t.host.publicOrigin = null;
  t.host.requestOrigin = () => null;
  assert.deepEqual((await t.server.info()).agents, {});
  // A server that can't read what an assistant's maker says about it connects none, whatever its address.
  t.host.publicOrigin = "https://mail.example";
  delete t.host.webDocument;
  assert.deepEqual((await t.server.info()).agents, {});
});
