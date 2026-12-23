// The whole way of an alert to a phone, with only Apple stood in for: the app gets its ticket from the real relay
// (relay/src), gives it to the real server, mail arrives, and what reaches Apple opens on the phone alone.

import assert from "node:assert/strict";
import { afterEach, beforeEach, test } from "node:test";
import type { MailAlert, RelayTicket } from "@usualmail/core";
import { createRelay, type Env } from "../../relay/src/index.ts";
import { webRandom } from "../src/index.ts";
import { historyFromKnown, KNOWN, makeServer, type TestServer } from "./helpers.ts";

const TOKEN = "c4".repeat(32);
const RELAY = "https://relay.example";
const base64 = (bytes: Uint8Array | ArrayBuffer) => Buffer.from(bytes as Uint8Array).toString("base64");

let t: TestServer;
let pushes: Array<{ url: string; collapse: string | null; body: { aps: unknown; sealed: string } }>;
let apple: () => Response;
let relay: (request: Request) => Promise<Response>;

beforeEach(async () => {
  pushes = [];
  apple = () => new Response(null, { status: 200 });
  const worker = createRelay({
    now: () => t.clock.now(),
    fetch: async (input, init) => {
      pushes.push({ url: String(input), collapse: new Headers(init?.headers).get("apns-collapse-id"), body: JSON.parse(String(init?.body)) });
      return apple();
    },
  });
  const { privateKey } = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  const open = { limit: async () => ({ success: true }) };
  const env: Env = {
    APNS_KEY: base64(await crypto.subtle.exportKey("pkcs8", privateKey)), APNS_KEY_ID: "KEY", APNS_TEAM_ID: "TEAM", APNS_TOPIC: "example.mail",
    TICKET_KEY: base64(webRandom.bytes(32)), TICKETS: open, SENDERS: open, PHONES: open,
  };
  relay = (request) => worker.fetch(request, env);
  t = await makeServer({ relayFetch: (input, init) => relay(new Request(input, init)) });
});
afterEach(() => t.close());

test("a phone's ticket, the server's sealed alert, Apple, and the phone that opens it; a phone Apple forgot is forgotten", async () => {
  const { inbox } = await t.connect({ address: "hello@acme.example", name: "Acme", history: [historyFromKnown] });
  const key = webRandom.bytes(32);
  const register = async () => {
    const asked = await relay(new Request(`${RELAY}/v1/tickets`, { method: "POST", body: JSON.stringify({ token: TOKEN, environment: "production" }) }));
    await t.server.registerPush(t.person, { relay: RELAY, ticket: ((await asked.json()) as RelayTicket).ticket, key: base64(key) });
  };
  await register();
  assert.deepEqual(await t.server.testPush(t.person), { result: "sent" });
  await t.receive(inbox, { from: KNOWN, subject: "The contract", text: "Could you sign it by Friday?" });

  const push = pushes[1]!;
  assert.equal(push.url, `https://api.push.apple.com/3/device/${TOKEN}`);
  assert.match(push.collapse!, /^[0-9a-f]{32}$/);
  const sealed = Buffer.from(push.body.sealed, "base64");
  const opened = await crypto.subtle.decrypt({ name: "AES-GCM", iv: sealed.subarray(0, 12) }, await crypto.subtle.importKey("raw", key as Uint8Array<ArrayBuffer>, "AES-GCM", false, ["decrypt"]), sealed.subarray(12));
  const alert = JSON.parse(Buffer.from(opened).toString()) as MailAlert;
  assert.deepEqual([alert.title, alert.subtitle, alert.body], ["Dana Whitfield", "The contract", "Could you sign it by Friday?"]);
  assert.ok(!JSON.stringify(push).includes("contract"));

  // 180 days on, the ticket is refused: the server forgets the phone until its app gives a new one.
  t.clock.advance(181 * 24 * 60 * 60_000);
  assert.equal((await t.server.testPush(t.person)).result, "refused");
  await assert.rejects(t.server.testPush(t.person), /turn them on in its settings/);
  await register();
  apple = () => Response.json({ reason: "Unregistered" }, { status: 410 });
  assert.deepEqual(await t.server.testPush(t.person), { result: "gone" });
  await assert.rejects(t.server.testPush(t.person), /turn them on in its settings/);
});
