// Alerts on their way to a phone (docs/contract-alerts.md, "Reaching an iPhone"): what the phone gives the server, what
// the relay is handed, that only the phone can open it, and what the server does with the relay's answers. The relay here
// is a stand-in; relay/test runs the real one behind this server.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { SEALED_ALERT_MAX, ServiceError, type Inbox, type MailAlert, type PushRegistration, type RelaySend, type RelaySent } from "@usualmail/core";
import { devices } from "../src/db/index.ts";
import { createApp } from "../src/rest/app.ts";
import { sealAlert } from "../src/alerts/seal.ts";
import { webRandom } from "../src/index.ts";
import type { DeliverInput, MemoryMailbox } from "../src/testing/index.ts";
import { historyFromKnown, KNOWN, makeServer, type TestServer } from "./helpers.ts";

const RELAY = "https://push.example";
const key = Buffer.from(webRandom.bytes(32)).toString("base64");
const phone: PushRegistration = { relay: RELAY, ticket: "ticket-1", key };
const MAIL = { from: KNOWN, subject: "The contract", text: "Could you sign it by Friday?" } satisfies DeliverInput;
const errorCode = (error: unknown) => (error instanceof ServiceError ? error.code : String(error));

/** What reached the relay, and what it says to each send in turn (`sent` once they run out). */
class FakeRelay {
  readonly sends: Array<RelaySend & { url: string }> = [];
  readonly answers: Array<RelaySent | Response | Error | (() => Promise<RelaySent>)> = [];

  readonly fetch: typeof fetch = async (input, init) => {
    assert.equal(init?.method, "POST");
    assert.equal(init?.redirect, "manual");
    this.sends.push({ url: String(input), ...JSON.parse(String(init?.body)) as RelaySend });
    const next = this.answers.shift() ?? { result: "sent" };
    const answer = typeof next === "function" ? await next() : next;
    if (answer instanceof Error) throw answer;
    return answer instanceof Response ? answer : Response.json(answer);
  };
}

/** As the app's notification extension opens it. */
async function open(sealed: string, secret = key): Promise<MailAlert> {
  const bytes = Buffer.from(sealed, "base64");
  const opened = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: bytes.subarray(0, 12) },
    await crypto.subtle.importKey("raw", Buffer.from(secret, "base64"), "AES-GCM", false, ["decrypt"]),
    bytes.subarray(12),
  );
  return JSON.parse(Buffer.from(opened).toString()) as MailAlert;
}

let t: TestServer;
let relay: FakeRelay;
let inbox: Inbox;
let mailbox: MemoryMailbox;
beforeEach(async () => {
  relay = new FakeRelay();
  t = await makeServer({ relayFetch: relay.fetch });
  ({ inbox, mailbox } = await t.connect({ address: "hello@acme.example", name: "Acme", history: [historyFromKnown] }));
});
afterEach(() => t.close());

const pushes = async () => (await t.host.db.select({ push: devices.push }).from(devices)).filter((row) => row.push !== null);

describe("registering a phone", () => {
  test("keeps what it gave sealed, and forgets it when asked or when the phone is removed", async () => {
    await t.server.registerPush(t.person, phone);
    const [row] = await pushes();
    for (const secret of [RELAY, "ticket-1", key]) assert.ok(!row!.push!.includes(secret));
    await t.server.removePush(t.person);
    assert.equal((await pushes()).length, 0);

    await t.server.registerPush(t.person, phone);
    const me = await t.server.me(t.person);
    assert.ok(!JSON.stringify([me, await t.server.listDevices(t.person)]).includes("push"), "no list tells of it");
    await t.server.revokeDevice(t.person, me.id);
    assert.equal((await pushes()).length, 0);
    await t.receive(inbox, MAIL).catch(() => {});
    assert.equal(relay.sends.length, 0);
  });

  test("takes an https relay without a path and a key of 32 bytes, from a person's device only", async () => {
    for (const wrong of [
      { relay: "http://push.example" }, { relay: "https://push.example/path" }, { relay: "https://user:word@push.example" }, { relay: "push.example" },
      { ticket: "" }, { ticket: "x".repeat(1_001) }, { key: key.slice(4) }, { key: "x".repeat(44) },
    ]) await assert.rejects(t.server.registerPush(t.person, { ...phone, ...wrong }), (e) => errorCode(e) === "invalid", JSON.stringify(wrong));
    const agent = await t.agent([inbox.id]);
    for (const call of [() => t.server.registerPush(agent.caller, phone), () => t.server.removePush(agent.caller), () => t.server.testPush(agent.caller)]) {
      await assert.rejects(call(), (e) => errorCode(e) === "needs_person");
    }
  });
});

describe("an alert for a phone", () => {
  test("goes to the relay sealed: only the phone's key opens it, and two of one thread share a mark that names nothing", async () => {
    await t.server.registerPush(t.person, phone);
    const letter = mailbox.deliver(MAIL);
    await t.sync(inbox);
    const thread = await t.threadBySubject(MAIL.subject);
    mailbox.deliver({ ...MAIL, subject: "Re: The contract", inReplyTo: letter.messageId! });
    await t.sync(inbox);
    await t.receive(inbox, { ...MAIL, subject: "Lunch?" });
    assert.equal(relay.sends.length, 3);
    const [first, second, third] = relay.sends;
    assert.equal(first!.collapse, second!.collapse);
    assert.deepEqual([first!.url, first!.ticket], [`${RELAY}/v1/send`, "ticket-1"]);
    const words = JSON.stringify({ ...first, sealed: Buffer.from(first!.sealed, "base64").toString("latin1") });
    for (const word of ["Dana", "contract", "Friday", inbox.id, thread.id, key]) assert.ok(!words.includes(word), word);
    const [alert] = await t.server.alerts(t.person);
    assert.deepEqual(await open(first!.sealed), alert);
    assert.match(first!.collapse!, /^[0-9a-f]{32}$/);
    assert.notEqual(first!.collapse, third!.collapse);
    await assert.rejects(open(first!.sealed, Buffer.from(webRandom.bytes(32)).toString("base64")));
  });

  test("two phones each get their own; one that didn't ask gets none", async () => {
    await t.server.registerPush(t.person, phone);
    const paired = async (name: string) => (await t.server.authenticate((await t.server.pair({ code: (await t.server.createPairingCode(t.person, { kind: "person" })).code, name })).token))!;
    const other = Buffer.from(webRandom.bytes(32)).toString("base64");
    await t.server.registerPush(await paired("Second phone"), { relay: RELAY, ticket: "ticket-2", key: other });
    await paired("A Mac");
    await t.receive(inbox, MAIL);
    const sent = new Map(relay.sends.map((send) => [send.ticket, send]));
    assert.deepEqual([...sent.keys()].sort(), ["ticket-1", "ticket-2"]);
    assert.equal((await open(sent.get("ticket-1")!.sealed)).title, "Dana Whitfield");
    assert.equal((await open(sent.get("ticket-2")!.sealed, other)).title, "Dana Whitfield");
    assert.notEqual(sent.get("ticket-1")!.collapse, sent.get("ticket-2")!.collapse);
  });

  test("a failed send is tried twice more, after 2 and 10 seconds, then dropped; its words are never logged", async () => {
    await t.server.registerPush(t.person, phone);
    relay.answers.push(new TypeError("fetch failed"), { result: "limited" }, new Response("busy", { status: 503 }));
    await t.receive(inbox, MAIL);
    assert.equal(relay.sends.length, 1);
    await t.tick(1_999);
    assert.equal(relay.sends.length, 1);
    await t.tick(1);
    assert.equal(relay.sends.length, 2);
    await t.tick(10_000);
    assert.equal(relay.sends.length, 3);
    await t.tick(60_000);
    assert.equal(relay.sends.length, 3);
    assert.equal((await pushes()).length, 1, "it stays registered");
    const logged = [...t.infos, ...t.errors].join("\n");
    assert.match(logged, /An alert didn't reach dev_\w+: The relay answered 503/);
    for (const word of ["Dana", "contract", "Friday", "ticket-1", key]) assert.ok(!logged.includes(word), word);
  });

  test("a retry goes to the phone as it is then: removed, it gets nothing", async () => {
    await t.server.registerPush(t.person, phone);
    relay.answers.push({ result: "failed" });
    await t.receive(inbox, MAIL);
    await t.server.removePush(t.person);
    await t.tick(2_000);
    assert.equal(relay.sends.length, 1);
  });

  test("gone or refused: the registration is dropped, unless the phone gave a newer one meanwhile", async () => {
    for (const result of ["gone", "refused"] as const) {
      await t.server.registerPush(t.person, phone);
      relay.answers.push({ result });
      await t.receive(inbox, { ...MAIL, subject: result });
      assert.equal((await pushes()).length, 0, result);
    }
    assert.deepEqual(await t.server.registerPush(t.person, phone), { kept: false }, "the phone learns that it was dropped");
    assert.deepEqual(await t.server.registerPush(t.person, phone), { kept: true });
    relay.answers.push(async () => {
      await t.server.registerPush(t.person, { ...phone, ticket: "ticket-new" });
      return { result: "gone" };
    });
    await t.receive(inbox, { ...MAIL, subject: "Meanwhile" });
    assert.equal((await pushes()).length, 1);
  });

  test("a test alert goes the same way and says how it went", async () => {
    await assert.rejects(t.server.testPush(t.person), (e) => errorCode(e) === "conflict");
    await t.server.registerPush(t.person, phone);
    assert.deepEqual(await t.server.testPush(t.person), { result: "sent" });
    assert.equal((await open(relay.sends[0]!.sealed)).title, "Alerts are on");
    assert.equal(relay.sends[0]!.collapse, undefined);
    relay.answers.push({ result: "failed", detail: "Apple answered 500" });
    assert.deepEqual(await t.server.testPush(t.person), { result: "failed", detail: "Apple answered 500" });
    relay.answers.push(Response.json({ result: "everything" }, { status: 418 }));
    assert.deepEqual(await t.server.testPush(t.person), { result: "failed", detail: "The relay answered 418" });
  });
});

describe("the size of a sealed alert", () => {
  const alert: MailAlert = { id: "alr_1", kind: "person", inboxId: "inb_1", threadId: "thr_1", messageId: "msg_1", title: "Ada", subtitle: "Hi", body: "Hello", at: "2026-11-16T09:30:00Z" };

  test("stays within what Apple takes, whatever the characters: the body is cut first", async () => {
    const family = "👨‍👩‍👧‍👦";
    const long = { ...alert, title: "Ada", subtitle: family.repeat(20), body: family.repeat(300) };
    const sealed = await sealAlert(long, key, webRandom);
    assert.ok(sealed.length <= SEALED_ALERT_MAX, String(sealed.length));
    const opened = await open(sealed);
    assert.equal(opened.title, "Ada");
    assert.ok(opened.body.endsWith("…"));
    const marks = `a${"\u0301".repeat(20_000)}`;
    assert.ok((await sealAlert({ ...alert, title: marks, subtitle: marks, body: marks }, key, webRandom)).length <= SEALED_ALERT_MAX);
    assert.deepEqual(await open(await sealAlert(alert, key, webRandom)), alert);
  });

  test("a sender's name made of endless marks holds nothing up", async () => {
    await t.server.registerPush(t.person, phone);
    await t.receive(inbox, { ...MAIL, from: { name: `Z${"\u0301".repeat(50_000)}`, email: KNOWN.email } });
    const opened = await open(relay.sends[0]!.sealed);
    assert.ok(opened.title.length <= 300, String(opened.title.length));
  });
});

describe("the routes", () => {
  test("a phone registers, asks for a test and stops with its own token; alerts and chosen senders answer over REST", async () => {
    const app = createApp(t.server, { scheduler: t.clock, log: t.host.log });
    const call = async (method: string, path: string, body?: unknown) => {
      const response = await app.request(path, {
        method, headers: { authorization: `Bearer ${t.personToken}`, "content-type": "application/json" }, ...(body !== undefined && { body: JSON.stringify(body) }),
      });
      return { status: response.status, said: response.status === 204 ? null : await response.json() as unknown };
    };
    assert.deepEqual(await call("PUT", "/v1/devices/me/push", phone), { status: 200, said: { kept: false } });
    assert.deepEqual(await call("PUT", "/v1/devices/me/push", phone), { status: 200, said: { kept: true } });
    assert.deepEqual(await call("POST", "/v1/devices/me/push/test"), { status: 200, said: { result: "sent" } });
    const chosen = { inboxId: inbox.id, address: KNOWN.email, alerts: "always" };
    assert.deepEqual(await call("PUT", "/v1/alerts/senders", chosen), { status: 200, said: { ...chosen, name: KNOWN.name } });
    assert.deepEqual(await call("GET", "/v1/alerts/senders"), { status: 200, said: [{ ...chosen, name: KNOWN.name }] });
    await t.receive(inbox, MAIL);
    const listed = (await call("GET", "/v1/alerts")).said as MailAlert[];
    assert.deepEqual(listed.map((each) => each.kind), ["sender"]);
    assert.deepEqual(await call("GET", "/v1/alerts?since=2026-11-16T09:30:00Z"), { status: 200, said: [] });
    assert.deepEqual((await call("PUT", "/v1/alerts/senders", { ...chosen, alerts: "default" })).said, null);
    assert.equal((await call("DELETE", "/v1/devices/me/push")).status, 204);
    assert.equal((await call("POST", "/v1/devices/me/push/test")).status, 409);
    assert.equal((await call("PUT", "/v1/devices/me/push", { ...phone, relay: "http://push.example" })).status, 400);
    assert.equal((await t.server.info()).alerts, true);
  });
});
