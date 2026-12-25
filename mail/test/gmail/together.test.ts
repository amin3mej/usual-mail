/**
 * Many changes in one `apply` against the fake Gmail: messages whose labels change alike go in one request, each
 * op's answer stays its own, and the mailbox ends up exactly as when every op goes alone.
 */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { FILED_CATEGORIES, STACKS, type ProviderOp } from "@usualmail/core";
import { createGmailProvider } from "../../src/index.ts";
import { SNOOZED_REFUSED_NOTE } from "../../src/gmail/apply.ts";
import { FakeGmail, plainMessage, syncAll } from "../../src/testing/index.ts";
import type { FakeMessage } from "../../src/testing/fake-gmail/store.ts";

const ADDRESS = "me@mail.example";
const ARCHIVE = { op: "place", inInbox: false, category: null, screened: false } as const;

async function setup(count: number, more: { fetch?: (fake: FakeGmail) => typeof fetch; quotaPerSecond?: number } = {}) {
  let now = Date.parse("2026-12-24T09:00:00Z");
  // Backoff waits on this clock, not the wall's.
  const clock = { now: () => now, sleep: async (ms: number) => void (now += ms) };
  const fake = new FakeGmail({ address: ADDRESS, now: clock.now });
  const provider = createGmailProvider(fake.credentials, { fetch: more.fetch?.(fake) ?? fake.fetch, clock, quotaPerSecond: more.quotaPerSecond ?? 1_000_000 });
  const messages: FakeMessage[] = [];
  for (let i = 0; i < count; i++) {
    messages.push(await fake.deliver(plainMessage({ from: "Fernhill <deals@fernhill.example>", to: ADDRESS, subject: `Offer ${i}` }).raw));
  }
  const labels = (message: FakeMessage) => [...message.labelIds].map((id) => fake.mailbox.labels.get(id)?.name ?? id).sort();
  /** The changes asked for since the last look, as "path × how often". */
  const asked = () => {
    const paths = fake.requests.splice(0).filter(({ method, path }) => method === "POST" && path.startsWith("/messages"))
      .map(({ path }) => path.replace(/^\/messages\/[^/]+\//, "/messages/…/"));
    return [...new Set(paths)].map((path) => `${path} × ${paths.filter((other) => other === path).length}`);
  };
  return { fake, provider, messages, labels, asked, now: clock.now };
}

describe("Gmail, many changes at once", () => {
  it("asks once per thousand messages that change alike", async () => {
    const { provider, messages, labels, asked } = await setup(1_100);
    const results = await provider.apply(messages.map(({ id }) => ({ ...ARCHIVE, ref: id })));
    assert.deepEqual(asked(), ["/messages/batchModify × 2"]);
    assert.deepEqual(results, messages.map(({ id }) => ({ ok: true, ref: id })), "an answer each, in order");
    assert.ok(messages.every((message) => !message.labelIds.has("INBOX") && message.labelIds.has("UNREAD")));

    await provider.apply(messages.map(({ id }) => ({ op: "seen", ref: id, seen: true })));
    assert.deepEqual(asked(), ["/messages/batchModify × 2"]);
    assert.deepEqual(labels(messages[1_050]!), []);
  });

  it("asks for each while that costs less of Gmail's quota", async () => {
    const { provider, messages, asked } = await setup(12);
    const refs = messages.map(({ id }) => id);
    await provider.apply(refs.slice(0, 10).map((ref) => ({ ...ARCHIVE, ref })));
    assert.deepEqual(asked(), ["/messages/…/modify × 10"], "50 units either way: no reason to join them");
    await provider.apply(refs.slice(0, 11).map((ref) => ({ ...ARCHIVE, ref, category: "newsletter" })));
    assert.deepEqual(asked(), ["/messages/batchModify × 1"]);
    await provider.apply(refs.slice(0, 2).map((ref) => ({ op: "trash", ref })));
    assert.deepEqual(asked(), ["/messages/…/trash × 2"]);
    await provider.apply(refs.slice(2, 5).map((ref) => ({ op: "trash", ref })));
    assert.deepEqual(asked(), ["/messages/batchModify × 1"], "trashing one costs four times a change of labels");
  });

  it("counts what a request for many costs of Gmail's quota", async () => {
    const { provider, messages, now } = await setup(11, { quotaPerSecond: 100 });
    const from = now();
    for (let i = 0; i < 20; i++) await provider.apply(messages.map(({ id }) => ({ op: "seen", ref: id, seen: i % 2 === 0 })));
    // 1,000 units, of which 750 are there at once.
    assert.equal(now() - from, 2_500);
  });

  it("trashes and brings back as Gmail's own trash does", async () => {
    const { provider, messages, labels, asked } = await setup(8);
    const state = await syncAll(provider, null);
    asked();
    await provider.apply(messages.map(({ id }) => ({ op: "trash", ref: id })));
    assert.deepEqual(asked(), ["/messages/batchModify × 1"]);
    assert.ok(messages.every((message) => labels(message).join() === "TRASH,UNREAD"));
    const trashed = await syncAll(provider, state);
    assert.ok([...trashed.view.values()].every((message) => message.placement.trashed));

    const results = await provider.apply(messages.map(({ id }) => ({ ...ARCHIVE, op: "untrash", ref: id, inInbox: true, category: "receipt" })));
    assert.deepEqual(asked(), ["/messages/batchModify × 1"]);
    assert.ok(results.every((result) => result.ok));
    assert.ok(messages.every((message) => labels(message).join() === "INBOX,UNREAD,Usual Mail/Receipts"));
    const back = await syncAll(provider, trashed);
    assert.ok([...back.view.values()].every(({ placement }) => !placement.trashed && placement.inInbox && placement.category === "receipt"));
  });

  it("mail brought back from the trash leaves it, beside mail that only goes to the same place", async () => {
    const { provider, messages, labels, asked } = await setup(24);
    const refs = messages.map(({ id }) => id);
    await provider.apply(refs.slice(12).map((ref) => ({ op: "trash", ref })));
    asked();
    await provider.apply(refs.map((ref, i) => ({ ...ARCHIVE, op: i < 12 ? "place" : "untrash", ref, inInbox: true })));
    assert.deepEqual(asked(), ["/messages/batchModify × 2"]);
    assert.deepEqual(messages.map(labels), refs.map(() => ["INBOX", "UNREAD"]));
  });

  it("a flag and a place on the same mails go one after the other, each answered", async () => {
    const { provider, messages, labels, asked } = await setup(20);
    const refs = messages.map(({ id }) => id);
    const results = await provider.apply([
      ...refs.map((ref) => ({ op: "seen", ref, seen: true }) as const),
      ...refs.slice(0, 15).map((ref) => ({ ...ARCHIVE, ref }) as const),
      ...refs.slice(15).map((ref) => ({ ...ARCHIVE, ref, category: "notification" }) as const),
    ]);
    assert.equal(results.length, 40);
    assert.ok(results.every((result) => result.ok));
    assert.deepEqual(asked(), ["/messages/batchModify × 2", "/messages/…/modify × 5"]);
    assert.deepEqual(messages.map(labels), refs.map((_, i) => (i < 15 ? [] : ["Usual Mail/Updates"])));
  });

  it("the last of two places for one mail wins, whatever goes together", async () => {
    const { provider, messages, labels } = await setup(30);
    const [first, ...rest] = messages.map(({ id }) => id);
    const as = (ref: string, category: "newsletter" | "receipt") => ({ ...ARCHIVE, ref, category });
    await provider.apply([...rest.map((ref) => as(ref, "receipt")), as(first!, "newsletter"), as(first!, "receipt")]);
    assert.deepEqual(labels(messages[0]!), ["UNREAD", "Usual Mail/Receipts"]);
    await provider.apply([as(first!, "receipt"), ...rest.map((ref) => as(ref, "newsletter")), as(first!, "newsletter"), as(rest[0]!, "receipt")]);
    assert.deepEqual([labels(messages[0]!), labels(messages[1]!)], [["UNREAD", "Usual Mail/Newsletters"], ["UNREAD", "Usual Mail/Receipts"]]);
  });

  it("when Gmail won't take them together, each is asked for alone and only the one it means is refused", async () => {
    const { provider, messages, asked } = await setup(12, {
      // Google doesn't say what it answers when one of the messages is gone: here, that the whole request is wrong.
      fetch: (fake) => async (input, init) => {
        const ids = String(input).includes("batchModify") ? (JSON.parse(String(init?.body)) as { ids: string[] }).ids : [];
        if (ids.some((id) => !fake.mailbox.messages.has(id))) {
          fake.requests.push({ method: "POST", path: "/messages/batchModify", query: new URLSearchParams() });
          return new Response(JSON.stringify({ error: { code: 404, message: "Requested entity was not found." } }), { status: 404 });
        }
        return fake.fetch(input, init);
      },
    });
    const gone = "0000000000000000";
    const results = await provider.apply([...messages.slice(0, 5).map(({ id }) => id), gone, ...messages.slice(5).map(({ id }) => id)].map((ref) => ({ ...ARCHIVE, ref })));
    assert.deepEqual(asked(), ["/messages/batchModify × 1", "/messages/…/modify × 13"]);
    assert.deepEqual(results.map((result) => result.ok), [...Array(5).fill(true), false, ...Array(7).fill(true)]);
    assert.equal(results[5]!.error, "Gmail no longer has this message.");
    assert.ok(messages.every((message) => !message.labelIds.has("INBOX")));
  });

  it("when Gmail can't take anything now, they all fail with its words and aren't asked for one by one", async () => {
    const { fake, provider, messages, asked } = await setup(12);
    fake.failNext(100, { status: 503, reason: "backendError", message: "Service unavailable", match: (_method, path) => path === "/messages/batchModify" });
    const results = await provider.apply(messages.map(({ id }) => ({ ...ARCHIVE, ref: id })));
    assert.deepEqual(asked(), ["/messages/batchModify × 7"], "one request and its retries");
    assert.ok(results.every((result) => !result.ok && /unavailable/i.test(result.error ?? "")), JSON.stringify(results[0]));
  });

  it("one by one, they stop at the first that says nothing would go through, and not at one Gmail chokes on", async () => {
    const { fake, provider, messages, asked } = await setup(8);
    const ops = messages.map(({ id }): ProviderOp => ({ op: "seen", ref: id, seen: true }));
    const about = (id: string) => (_method: string, path: string) => path === `/messages/${id}/modify`;
    fake.failNext(7, { status: 500, reason: "backendError", message: "Internal error", match: about(messages[2]!.id) });
    assert.deepEqual((await provider.apply(ops)).map(({ ok }) => ok), [true, true, false, true, true, true, true, true]);
    assert.deepEqual(asked(), ["/messages/…/modify × 14"], "the one and its retries, and the others");
    fake.failNext(100, { status: 503, reason: "backendError", message: "Service unavailable", match: (_method, path) => path.endsWith("/modify") && !path.includes(messages[0]!.id) });
    const results = await provider.apply([...ops, { op: "trash", ref: messages[7]!.id }]);
    assert.deepEqual(asked(), ["/messages/…/modify × 8"], "the first, then the second and its retries");
    assert.deepEqual(results.map(({ ok }) => ok), [true, ...Array(8).fill(false)]);
    assert.ok(results.slice(1).every(({ error }) => /unavailable/i.test(error!)));
  });

  it("what Gmail refuses to make a label for is said on each op that wanted it", async () => {
    const { fake, provider, messages, labels, asked } = await setup(24);
    fake.refusedLabelNames.add("usual mail/snoozed").add("usual mail/tasks");
    const results = await provider.apply(messages.map(({ id }, i) => ({ ...ARCHIVE, ref: id, ...(i % 2 ? { snoozed: true } : { task: true }) })));
    // Without their labels the two kinds change alike, so they go together; the answers still differ.
    assert.deepEqual(asked(), ["/messages/batchModify × 1"]);
    assert.deepEqual(results.slice(0, 2), [
      { ok: true, ref: messages[0]!.id, withoutTask: true },
      { ok: true, ref: messages[1]!.id, note: SNOOZED_REFUSED_NOTE, withoutSnoozed: true },
    ]);
    assert.ok(messages.every((message) => labels(message).join() === "UNREAD"));
  });

  it("leaves the mailbox as it would be with every op asked for alone", async () => {
    let state = 7;
    const random = (below: number) => {
      state = (state * 1_103_515_245 + 12_345) % 2 ** 31;
      return Math.floor((state / 2 ** 31) * below);
    };
    const one = <T>(list: readonly T[]) => list[random(list.length)]!;
    const opFor = (ref: string): ProviderOp => {
      const kind = random(10);
      if (kind < 3) return { op: "seen", ref, seen: random(3) > 0 };
      if (kind < 5) return { op: "trash", ref };
      const inInbox = random(2) === 0;
      return {
        op: kind < 7 ? "untrash" : "place", ref, inInbox, screened: random(5) === 0,
        category: random(2) ? null : one(FILED_CATEGORIES),
        ...(random(5) === 0 && { stack: one(STACKS) }),
        ...(kind >= 7 && random(3) === 0 && { keepInbox: true as const }),
      };
    };
    const together = await setup(40);
    const alone = await setup(40);
    for (let round = 0; round < 12; round++) {
      // The same change for many, then a few of each kind.
      const alike = opFor("");
      const at = Array.from({ length: 60 }, () => random(40));
      const ops = at.map((index) => ({ index, op: random(3) ? alike : opFor("") }));
      const results = await together.provider.apply(ops.map(({ index, op }) => ({ ...op, ref: together.messages[index]!.id })));
      assert.ok(results.every((result) => result.ok), JSON.stringify(results.find((result) => !result.ok)));
      for (const { index, op } of ops) await alone.provider.apply([{ ...op, ref: alone.messages[index]!.id }]);
      // A message in the trash may keep INBOX when trashed alone (Google doesn't say); nothing reads it there.
      const seen = ({ messages, labels }: typeof together) => messages.map((message) => labels(message).filter((name) => name !== "INBOX" || !message.labelIds.has("TRASH")));
      assert.deepEqual(seen(together), seen(alone), `round ${round}`);
    }
    assert.ok(together.asked().some((line) => line.startsWith("/messages/batchModify")), "some did go together");
  });
});
