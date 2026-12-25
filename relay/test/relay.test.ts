// The relay on a stand-in for Apple's push service: tickets, what Apple is told, what the relay makes of its answers, and
// what it refuses. server/test/alerts-relay.test.ts runs it behind the real server.

import assert from "node:assert/strict";
import { beforeEach, describe, test, type TestContext } from "node:test";
import { fromBase64Url } from "../src/base64.ts";
import { createRelay, type Env } from "../src/index.ts";
import { clientKey } from "../src/requests.ts";

const START = Date.parse("2026-11-16T09:30:00Z");
const DAY = 24 * 60 * 60_000;
/** The start of the 40 minutes `START` is in, which end at 10:00. */
const SLOT = Date.parse("2026-11-16T09:20:00Z");
const TOKEN = "a1".repeat(32);
const SEALED = Buffer.from("sealed for the phone alone").toString("base64");

const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
const p8 = `-----BEGIN PRIVATE KEY-----\n${Buffer.from(await crypto.subtle.exportKey("pkcs8", pair.privateKey)).toString("base64").replace(/.{64}/g, "$&\n")}\n-----END PRIVATE KEY-----\n`;
const randomKey = () => Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString("base64");

interface Push {
  url: string;
  headers: Headers;
  body: unknown;
}

let now: number;
let pushes: Push[];
let answers: Array<Response | Error>;
let env: Env;
/** Each limiter's keys, and the most each takes. */
let asked: Record<"TICKETS" | "SENDERS" | "PHONES", string[]>;
let most: number;
let relay: ReturnType<typeof createRelay>;

const apple: typeof fetch = async (input, init) => {
  pushes.push({ url: String(input), headers: new Headers(init?.headers), body: JSON.parse(String(init?.body)) as unknown });
  const answer = answers.shift() ?? new Response(null, { status: 200 });
  if (answer instanceof Error) throw answer;
  return answer;
};
const refusal = (status: number, reason: string) => Response.json({ reason }, { status });

beforeEach(() => {
  now = START;
  pushes = [];
  answers = [];
  asked = { TICKETS: [], SENDERS: [], PHONES: [] };
  most = Infinity;
  const limiter = (name: keyof typeof asked) => ({
    limit: async ({ key }: { key: string }) => ({ success: asked[name].push(key) <= most }),
  });
  env = {
    APNS_KEY: p8, APNS_KEY_ID: "KEY1234567", APNS_TEAM_ID: "TEAM123456", APNS_TOPIC: "example.mail", TICKET_KEY: randomKey(),
    TICKETS: limiter("TICKETS"), SENDERS: limiter("SENDERS"), PHONES: limiter("PHONES"),
  };
  relay = createRelay({ fetch: apple, now: () => now });
});

async function post(path: string, body: unknown, address = "192.0.2.7"): Promise<{ status: number; said: Record<string, unknown> }> {
  const response = await relay.fetch(new Request(`https://relay.example${path}`, {
    method: "POST", headers: { "cf-connecting-ip": address }, body: typeof body === "string" ? body : JSON.stringify(body),
  }), env);
  return { status: response.status, said: await response.json() as Record<string, unknown> };
}
const ticketFor = async (input: object = {}) => (await post("/v1/tickets", { token: TOKEN, environment: "production", ...input })).said.ticket as string;

/** Keeps what the relay logs out of the test's own output, and answers with it. */
function quiet(t: TestContext): () => string {
  const logged = t.mock.method(console, "error", () => {});
  return () => logged.mock.calls.map((call) => call.arguments.join(" ")).join("\n");
}

describe("a ticket", () => {
  test("holds the phone's token sealed, for 180 days, and is another one each time", async () => {
    const { status, said } = await post("/v1/tickets", { token: TOKEN.toUpperCase(), environment: "production" });
    assert.deepEqual([status, said.expiresAt], [200, "2027-05-15T09:30:00.000Z"]);
    const ticket = said.ticket as string;
    assert.ok(ticket.length < 400);
    assert.ok(!Buffer.from(fromBase64Url(ticket)!).toString("latin1").includes(TOKEN));
    assert.notEqual(await ticketFor(), ticket);
    assert.equal(pushes.length, 0);
  });

  test("is for a token of Apple's and one of its two services", async () => {
    for (const wrong of [{ token: "xyz" }, { token: `${TOKEN}/../x` }, { token: undefined }, { environment: "sandbox" }, { environment: "toString" }]) {
      assert.equal((await post("/v1/tickets", { token: TOKEN, environment: "production", ...wrong })).status, 400, JSON.stringify(wrong));
    }
  });
});

describe("a send", () => {
  test("reaches Apple with the sealed alert as it came, and nothing that names the mail", async () => {
    const answer = await post("/v1/send", { ticket: await ticketFor(), sealed: SEALED, collapse: "ab".repeat(16) });
    assert.deepEqual(answer, { status: 200, said: { result: "sent" } });
    const [push] = pushes;
    assert.equal(push!.url, `https://api.push.apple.com/3/device/${TOKEN}`);
    assert.deepEqual(push!.body, { aps: { alert: { title: "New mail" }, sound: "default", "mutable-content": 1 }, sealed: SEALED });
    const { authorization, ...headers } = Object.fromEntries(push!.headers);
    assert.deepEqual(headers, {
      "apns-topic": "example.mail", "apns-push-type": "alert", "apns-priority": "10",
      "apns-expiration": String((START + DAY) / 1000), "apns-collapse-id": "ab".repeat(16),
    });
    const [header, claims, signature] = authorization!.replace(/^bearer /, "").split(".");
    const read = (part: string) => JSON.parse(Buffer.from(fromBase64Url(part)!).toString()) as unknown;
    assert.deepEqual([read(header!), read(claims!)], [{ alg: "ES256", kid: "KEY1234567" }, { iss: "TEAM123456", iat: SLOT / 1000 }]);
    assert.ok(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pair.publicKey, fromBase64Url(signature!)!, Buffer.from(`${header}.${claims}`)));
  });

  test("goes to Apple's development service for a phone that says so, without a collapse id when none is given", async () => {
    await post("/v1/send", { ticket: await ticketFor({ environment: "development" }), sealed: SEALED });
    assert.equal(pushes[0]!.url, `https://api.sandbox.push.apple.com/3/device/${TOKEN}`);
    assert.equal(pushes[0]!.headers.get("apns-collapse-id"), null);
  });

  test("Apple's token is made once for every 40 minutes, and again at once when Apple says it is no good", async (t) => {
    quiet(t);
    const ticket = await ticketFor();
    const send = () => post("/v1/send", { ticket, sealed: SEALED });
    await send();
    now = SLOT + 40 * 60_000 - 1;
    await send();
    now += 1;
    answers.push(refusal(403, "ExpiredProviderToken"));
    assert.deepEqual((await send()).said, { result: "failed", detail: "Apple answered 403 (ExpiredProviderToken)" });
    now += 1_000;
    await send();
    const [first, second, third, fourth] = pushes.map((push) => push.headers.get("authorization"));
    assert.equal(first, second);
    assert.notEqual(second, third);
    assert.notEqual(third, fourth);
  });

  test("every copy of the Worker says the same time to Apple, whenever it began", async () => {
    const ticket = await ticketFor();
    await post("/v1/send", { ticket, sealed: SEALED });
    now += 25 * 60_000;
    relay = createRelay({ fetch: apple, now: () => now });
    await post("/v1/send", { ticket, sealed: SEALED });
    const words = pushes.map((push) => push.headers.get("authorization")!.split(".").slice(0, 2).join("."));
    assert.equal(words[0], words[1]);
  });

  test("says what came of it: gone, limited, failed", async (t) => {
    const logged = quiet(t);
    const ticket = await ticketFor();
    const said = async (answer: Response | Error) => {
      answers.push(answer);
      return (await post("/v1/send", { ticket, sealed: SEALED })).said;
    };
    assert.deepEqual(await said(refusal(410, "Unregistered")), { result: "gone" });
    assert.deepEqual(await said(refusal(400, "BadDeviceToken")), { result: "gone" });
    assert.deepEqual(await said(refusal(400, "DeviceTokenNotForTopic")), { result: "gone" });
    assert.deepEqual(await said(refusal(429, "TooManyRequests")), { result: "limited", detail: "Apple answered 429 (TooManyRequests)" });
    assert.deepEqual(await said(new Response("busy", { status: 503 })), { result: "failed", detail: "Apple answered 503" });
    assert.deepEqual(await said(new TypeError(`fetch failed for ${TOKEN}`)), { result: "failed", detail: "Apple's push service couldn't be reached" });
    assert.ok(!logged().includes(TOKEN));
  });

  test("refuses a ticket of another relay, a changed one, one that has expired and what isn't one", async () => {
    const ticket = await ticketFor();
    const said = async (given: string) => (await post("/v1/send", { ticket: given, sealed: SEALED })).said.result;
    now += 180 * DAY - 1;
    assert.equal(await said(ticket), "sent");
    now += 1;
    assert.equal(await said(ticket), "refused");
    now = START;
    const last = ticket.at(-1) === "A" ? "Q" : "A";
    for (const wrong of [ticket.slice(0, -1) + last, `B${ticket.slice(1)}`, "", "!!", "AQ", ticket.slice(0, 30)]) assert.equal(await said(wrong), "refused", wrong);
    env.TICKET_KEY = randomKey();
    assert.equal(await said(ticket), "refused");
    assert.equal(pushes.length, 1);
  });

  test("takes base64 of at most 3,000 characters and a hexadecimal collapse id", async () => {
    const ticket = await ticketFor();
    for (const wrong of [{ sealed: "A".repeat(3_004) }, { sealed: "" }, { sealed: "\"}" }, { sealed: 7 }, { collapse: "two words" }, { collapse: "a".repeat(65) }, { ticket: "x".repeat(1_001) }, { ticket: 7 }]) {
      assert.equal((await post("/v1/send", { ticket, sealed: SEALED, ...wrong })).status, 400, JSON.stringify(wrong));
    }
    assert.equal((await post("/v1/send", { ticket, sealed: "A".repeat(3_000), collapse: "a".repeat(64) })).said.result, "sent");
  });
});

describe("limits", () => {
  test("tickets count by address, sends by address and by phone", async () => {
    const ticket = await ticketFor();
    await post("/v1/send", { ticket, sealed: SEALED }, "2001:db8:1:2:3:4:5:6");
    assert.deepEqual(asked, { TICKETS: ["192.0.2.7"], SENDERS: ["2001:db8:1:2::/64"], PHONES: [TOKEN] });
    most = 1;
    assert.equal((await post("/v1/tickets", { token: TOKEN, environment: "production" })).status, 429);
    assert.deepEqual(await post("/v1/send", { ticket, sealed: SEALED }), { status: 429, said: { result: "limited" } });
    assert.equal(pushes.length, 1);
  });

  test("servers on Cloudflare share an address, so only the phone counts what they send", async () => {
    const ticket = await ticketFor();
    const workers = "2a06:98c0:3600::103";
    assert.equal((await post("/v1/send", { ticket, sealed: SEALED }, workers)).said.result, "sent");
    assert.deepEqual(asked, { TICKETS: ["192.0.2.7"], SENDERS: [], PHONES: [TOKEN] });
    // Tickets are asked for by phones, never by a Worker, so there the shared address counts like any other.
    await post("/v1/tickets", { token: TOKEN, environment: "production" }, workers);
    assert.deepEqual(asked.TICKETS, ["192.0.2.7", "2a06:98c0:3600:0::/64"]);
  });

  test("an IPv6 caller counts under its /64, however the address is written", () => {
    const key = (address: string) => clientKey(new Request("https://relay.example", { headers: { "cf-connecting-ip": address } }));
    assert.equal(key("192.0.2.7"), "192.0.2.7");
    for (const address of ["2001:db8::1", "2001:0DB8:0:0:9:9:9:9", "2001:db8:0:0::"]) assert.equal(key(address), "2001:db8:0:0::/64", address);
    assert.equal(key("::1"), "0:0:0:0::/64");
  });
});

describe("anything else", () => {
  test("isn't found, isn't JSON or is too large", async () => {
    const get = async (path: string) => (await relay.fetch(new Request(`https://relay.example${path}`), env)).status;
    assert.deepEqual([await get("/"), await get("/v1/send"), (await post("/v1/other", {})).status], [404, 404, 404]);
    for (const wrong of ["", "not json", "[]", "null", "7"]) assert.equal((await post("/v1/send", wrong)).status, 400, wrong);
    assert.equal((await post("/v1/send", JSON.stringify({ ticket: "x".repeat(9_000) }))).status, 413);
  });

  test("its health says what is missing, and whether both keys can be used", async (t) => {
    const health = async () => {
      const response = await relay.fetch(new Request("https://relay.example/healthz"), env);
      return [response.status, await response.json()];
    };
    assert.deepEqual(await health(), [200, { ok: true }]);
    const ticketKey = env.TICKET_KEY;
    env.TICKET_KEY = "too short";
    assert.deepEqual(await health(), [503, { ok: false, detail: "TICKET_KEY isn't 32 bytes in base64" }]);
    env.TICKET_KEY = ticketKey;
    relay = createRelay({ fetch: apple, now: () => now });
    env.APNS_KEY = "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----";
    assert.deepEqual(await health(), [503, { ok: false, detail: "APNS_KEY isn't a .p8 key" }]);
    // A send then fails without a word of why to the caller, and the log says it.
    const logged = quiet(t);
    assert.equal((await post("/v1/send", { ticket: await ticketFor(), sealed: SEALED })).status, 500);
    assert.match(logged(), /APNS_KEY isn't a \.p8 key/);
    env.APNS_KEY = "";
    env.APNS_KEY_ID = "";
    assert.deepEqual(await health(), [503, { ok: false, missing: ["APNS_KEY", "APNS_KEY_ID"] }]);
  });
});
