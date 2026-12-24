/** How the Outlook provider talks to Graph: immutable ids, four requests at most, Microsoft's waits, and failures. */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { SIGN_IN_REFUSED } from "@usualmail/core";
import { BATCH_SIZE, codesOf, GraphClient, GraphDataError, OutcomeUnknown, pathOf, queryOf, type GraphCall } from "../../src/outlook/client.ts";
import { REQUESTS_AT_ONCE, Slots } from "../../src/outlook/slots.ts";
import { TokenKeeper } from "../../src/outlook/token.ts";
import { syncAll, type FakeGraph } from "../../src/testing/index.ts";
import type { Clock } from "../../src/web-api.ts";
import { ADDRESS, DAY, failure, HOUR, outgoing, sentWhole, setup, TestClock } from "./setup.ts";

/** The client alone, on the fake, for what the provider's methods don't show. */
function clientOf({ fake, clock }: { fake: FakeGraph; clock: Clock }, maxRetries = 6): GraphClient {
  const token = new TokenKeeper({ tenant: "common", ...fake.credentials, refreshToken: fake.tokens.newest }, { fetch: fake.fetch, clock, maxRetries, timeoutMs: 1000 });
  return new GraphClient({ fetch: fake.fetch, clock, token, slots: new Slots(clock), maxRetries, timeoutMs: 1000 });
}

const me = (n: number): GraphCall => ({ method: "GET", url: `/me?$select=mail&n=${n}` });

describe("Outlook: requests to Graph", () => {
  it("every request asks for immutable ids, each part of a batch too, and goes to Graph's address only", async () => {
    const { fake, provider, deliver } = setup();
    const mail = await deliver("Mail");
    const file = { filename: "large.bin", mimeType: "application/octet-stream", content: Buffer.alloc(3 * 1024 * 1024) };
    await provider.verify();
    const state = await syncAll(provider, null);
    await provider.apply([{ op: "seen", ref: mail.id, seen: true }, { op: "place", ref: mail.id, inInbox: false, category: "receipt", screened: false }]);
    await syncAll(provider, state);
    await provider.search!({ words: ["mail"], phrases: [], exclude: [] }, { limit: 5 });
    await provider.fetchThread!(mail.conversationId);
    await provider.send(outgoing({ inReplyTo: state.view.get(mail.id)!.messageId!, threadKey: mail.conversationId, files: [file] }));
    const graph = fake.requests.filter(({ url, method }) => !url.startsWith("https://") && method !== "PUT");
    assert.ok(graph.length > 30, String(graph.length));
    for (const { headers, method, url } of graph) assert.match(headers.prefer ?? "", /^IdType="ImmutableId"/, `${method} ${url}`);
    const others = fake.requests.filter(({ url }) => url.startsWith("https://"));
    for (const { url, headers } of others) {
      assert.match(url, /^https:\/\/(login\.microsoftonline\.com|outlook\.office\.com)\//);
      assert.equal(headers.authorization, undefined, "the access token goes to Graph alone");
    }
    assert.ok(others.some(({ url }) => url.includes("AttachmentSessions")));
  });

  it("never has more than four requests at the mailbox, however much is asked at once, and still goes on side by side", async () => {
    const { fake, provider, deliver } = setup({ latencyMs: 1 });
    for (let i = 0; i < 12; i++) await deliver(`Mail ${i}`, { age: i * HOUR });
    const [state] = await Promise.all([
      syncAll(provider, null), provider.verify(), provider.sendAddresses!(), provider.search!({ words: ["mail"], phrases: [], exclude: [] }, { limit: 10 }),
      provider.apply(fake.mailbox.all().map(({ id }) => ({ op: "seen" as const, ref: id, seen: true }))),
    ]);
    assert.equal(state.view.size, 12);
    assert.equal(fake.peakInFlight, REQUESTS_AT_ONCE);
  });

  it("waits as long as Microsoft says after 429, the whole mailbox with it", async () => {
    const { fake, clock, open, deliver } = setup();
    const mail = await deliver("Mail");
    fake.failNext(1, { status: 429, code: "ApplicationThrottled", retryAfter: 45, match: /\$value/ });
    const began = clock.now();
    const at: Array<[string, number]> = [];
    const watched = open({ fetch: (url, init) => (at.push([decodeURIComponent(url), clock.now() - began]), fake.fetch(url, init)) });
    await watched.sync(null);
    const values = at.filter(([url]) => url.includes("$value"));
    assert.equal(values.length, 2);
    assert.ok(values[1]![1] - values[0]![1] >= 45_000);
    assert.ok(at.every(([, when]) => when === 0 || when >= 45_000), "nothing else was asked meanwhile");
    assert.equal((await watched.fetchThread!(mail.conversationId)).length, 1);
  });

  it("starts nothing else while it waits after a 429, though there is room for more at once", async () => {
    const { fake } = setup();
    // A clock that stands still until the test moves it on.
    let now = 0;
    const sleepers: Array<() => void> = [];
    const client = clientOf({ fake, clock: { now: () => now, sleep: () => new Promise((wake) => sleepers.push(wake)) } });
    const turns = async (count: number) => {
      for (let i = 0; i < count; i++) await new Promise((resolve) => setImmediate(resolve));
    };
    fake.failNext(1, { status: 429, retryAfter: 45, match: /n=1$/ });
    const first = client.answer(me(1));
    while (!sleepers.length) await turns(1);
    const second = client.answer(me(2));
    await turns(20);
    assert.equal(fake.requests.filter(({ url }) => /n=2$/.test(url)).length, 0);
    now += 50_000;
    for (const wake of sleepers) wake();
    assert.deepEqual([(await first).status, (await second).status], [200, 200]);
  });

  it("tries again after Microsoft's own problems and broken connections, waiting longer each time", async () => {
    const at = setup();
    for (const fault of [{ status: 503, code: "ServiceUnavailable" }, { status: 504 }, { drop: "after" as const }, { drop: "never" as const }]) at.fake.failNext(1, { ...fault, match: /^GET \/me\?/ });
    assert.equal((await clientOf(at).request<{ mail?: string }>(me(1))).mail, ADDRESS);
    assert.equal(at.clock.waits.length, 4);
    at.clock.waits.forEach((ms, n) => assert.ok(ms >= 1000 * 2 ** n && ms < 1000 * 2 ** n + 1000, `${ms} ms at the ${n + 1}. try`));
  });

  it("gives up in the end, in words that name no address and don't ask for a new sign-in", async () => {
    const faults = [
      [{ status: 503, code: "ServiceUnavailable" }, /^Outlook answered 503, ServiceUnavailable\.$/],
      [{ drop: "before" }, /^Couldn't reach Microsoft: ECONNRESET\.$/],
      [{ status: 429 }, /slow down for this mailbox/],
    ] as const;
    for (const [fault, words] of faults) {
      const { fake, provider, clock } = setup({}, { maxRetries: 3 });
      fake.failNext(100, { ...fault, match: /mailFolders\/inbox|^GET \/me\?/ });
      const error = await failure(provider.verify());
      assert.match(error.message, words);
      assert.notEqual(error.name, SIGN_IN_REFUSED);
      assert.equal(clock.waits.length, 3);
    }
  });

  it("a mailbox that is full says what to do about it", async () => {
    const { fake, provider } = setup();
    fake.failNext(5, { status: 403, code: "ErrorQuotaExceeded", match: /messages\/delta/ });
    assert.match((await failure(provider.sync(null))).message, /mailbox is full.*Make room/);
  });

  it("shows Graph's most exact code, never its words", async () => {
    const nested = { error: { code: "BadRequest", message: "x", innerError: { code: "ErrorInvalidThing", innererror: { code: "ErrorMoreExact" } } } };
    assert.deepEqual(codesOf({ status: 400, body: nested }), ["BadRequest", "ErrorInvalidThing", "ErrorMoreExact"]);
    assert.deepEqual(codesOf({ status: 400, body: { error: { code: "no code, but words <b>" } } }), []);
    assert.deepEqual(codesOf({ status: 400, body: "<html>" }), []);
  });
});

describe("Outlook: batches", () => {
  it("go out twenty at a time and give each part its own answer, in the order asked, whatever order they come in", async () => {
    const at = setup();
    const answers = await clientOf(at).batch(Array.from({ length: 45 }, (_, n) => (n % 9 === 4 ? { method: "GET", url: `/me/messages/AAgone${n}` } : me(n))));
    assert.equal(answers.length, 45);
    answers.forEach(({ status }, n) => assert.equal(status, n % 9 === 4 ? 404 : 200, String(n)));
    const batches = at.fake.requests.filter(({ url }) => url === "/$batch").map(({ body }) => (JSON.parse(body) as { requests: unknown[] }).requests.length);
    assert.deepEqual(batches, [BATCH_SIZE, BATCH_SIZE, 5]);
  });

  it("ask again only for the parts that failed, after the longest wait any of them was told", async () => {
    const at = setup();
    at.fake.failNext(1, { status: 429, retryAfter: 30, match: /n=2$/ });
    at.fake.failNext(1, { status: 503, retryAfter: 90, match: /n=5$/ });
    const answers = await clientOf(at).batch(Array.from({ length: 8 }, (_, n) => me(n)));
    assert.ok(answers.every(({ status }) => status === 200));
    const parts = at.fake.requests.filter(({ part }) => part).map(({ url }) => Number(/n=(\d)$/.exec(url)![1]));
    assert.deepEqual(parts.slice(0, 8), [0, 1, 2, 3, 4, 5, 6, 7]);
    assert.deepEqual(parts.slice(8), [2, 5]);
    assert.ok(Math.max(...at.clock.waits) >= 90_000);
  });

  it("leave a part that keeps failing as it is, beside the others' answers", async () => {
    const at = setup();
    at.fake.failNext(50, { status: 500, code: "ErrorInternalServerError", match: /n=1$/ });
    const answers = await clientOf(at, 2).batch([me(0), me(1), me(2)]);
    assert.deepEqual(answers.map(({ status }) => status), [200, 500, 200]);
    assert.equal(at.clock.waits.length, 2);
  });

  it("are sent again whole when the batch itself wasn't answered", async () => {
    const at = setup();
    at.fake.failNext(1, { status: 502, match: /\$batch/ });
    at.fake.failNext(1, { drop: "after", match: /\$batch/ });
    assert.deepEqual((await clientOf(at).batch([me(0), me(1)])).map(({ status }) => status), [200, 200]);
    assert.equal(at.fake.requests.filter(({ url }) => url === "/$batch").length, 3);
  });

  it("an answer that isn't JSON is an error, not a crash", async () => {
    const at = setup();
    const fetched = at.fake.fetch;
    const token = new TokenKeeper({ tenant: "common", ...at.fake.credentials }, { fetch: fetched, clock: at.clock, maxRetries: 0, timeoutMs: 1000 });
    for (const body of ["<html>", "{}", '{"responses":5}']) {
      const client = new GraphClient({ fetch: async () => new Response(body), clock: at.clock, token, slots: new Slots(at.clock), maxRetries: 0, timeoutMs: 1000 });
      await assert.rejects(client.batch([me(0), me(1)]), GraphDataError);
    }
  });
});

describe("Outlook: what must not happen twice", () => {
  const once: GraphCall = { method: "POST", url: "/me/messages/AAx/send", once: true };

  it("is asked again only when Microsoft didn't take it, or was never reached", async () => {
    const at = setup();
    for (const status of [408, 429, 509]) at.fake.failNext(1, { status, retryAfter: 3, match: /send/ });
    at.fake.failNext(1, { drop: "never", match: /send/ });
    assert.equal((await clientOf(at).answer(once)).status, 404);
    assert.equal(at.fake.requests.filter(({ url }) => url.endsWith("/send")).length, 5);
  });

  it("is unclear after anything else, and not asked again", async () => {
    for (const fault of [{ status: 500 }, { status: 503 }, { status: 504 }, { drop: "before" as const }, { drop: "after" as const }]) {
      const at = setup();
      at.fake.failNext(1, { ...fault, match: /send/ });
      await assert.rejects(clientOf(at).answer(once), OutcomeUnknown);
      assert.equal(at.fake.requests.filter(({ url }) => url.endsWith("/send")).length, 1);
    }
  });
});

describe("Outlook: turns", () => {
  it("a batch waits until every place is free, and nobody overtakes it", async () => {
    const slots = new Slots(new TestClock());
    const order: string[] = [];
    let running = 0;
    let most = 0;
    const task = (name: string, weight: number) => slots.run(weight, async () => {
      order.push(name);
      running += Math.min(weight, slots.size);
      most = Math.max(most, running);
      await new Promise((resolve) => setTimeout(resolve, 2));
      running -= Math.min(weight, slots.size);
    });
    await Promise.all([task("one", 1), task("two", 1), task("batch of 20", 20), task("three", 1), task("batch of 2", 2), task("four", 1), task("five", 1)]);
    assert.deepEqual(order, ["one", "two", "batch of 20", "three", "batch of 2", "four", "five"]);
    assert.equal(most, 4);
  });

  it("a place is given back when a task fails", async () => {
    const slots = new Slots(new TestClock());
    for (let i = 0; i < 6; i++) await assert.rejects(slots.run(4, () => Promise.reject(new Error("no"))));
    assert.equal(await slots.run(4, async () => "there"), "there");
  });
});

describe("Outlook: links and times", () => {
  it("follows only links under Graph's own address, so the token never goes elsewhere", () => {
    assert.equal(pathOf("https://graph.microsoft.com/v1.0/me/messages?$skip=10"), "/me/messages?$skip=10");
    const others = ["https://graph.microsoft.com.evil.example/v1.0/me", "https://evil.example/v1.0/me", "http://graph.microsoft.com/v1.0/me", "/me", undefined];
    for (const link of others) assert.throws(() => pathOf(link), GraphDataError);
    assert.equal(queryOf({ $filter: "a eq 'b c&d'", $top: 5, $select: undefined }), "?$filter=a%20eq%20'b%20c%26d'&$top=5");
  });

  it("goes by Microsoft's clock: a server whose own is days off still tells new mail from old", async () => {
    for (const off of [-3 * DAY, 3 * DAY]) {
      const { clock, fake, open, deliver } = setup();
      // Microsoft (the fake) keeps the right time; the server's own clock is wrong, and it restarts before every sync.
      const server = () => open({ clock: { now: () => clock.now() + off, sleep: (ms) => clock.sleep(ms) } });
      const old = await deliver("Old", { age: 10 * DAY });
      let state = await syncAll(server(), null);
      for (const [hour, read] of [[1, true], [2, false], [3, true]] as const) {
        clock.pass(HOUR);
        await deliver(`New ${hour}`);
        fake.mailbox.setRead(old, read);
        state = await syncAll(server(), state);
        assert.deepEqual([sentWhole(state), state.changed, state.unknownChanged], [[`New ${hour}`], [old.id], []], `${off / DAY} days`);
      }
    }
  });
});
