// A rule and the mail an inbox already holds: how much of it a match fits, and sorting that by the rule as one step of
// undo (docs/contract-rules.md).

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { Sqlite3Client } from "@libsql/client/sqlite3";
import { ServiceError, type ActionInput, type ApplyRuleInput, type Inbox, type RuleMatch, type Thread } from "@usualmail/core";
import { createApp } from "../src/rest/app.ts";
import type { DeliverInput, MemoryMailbox } from "../src/testing/index.ts";
import { at, content, DAY, historyFromKnown, HOUR, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

const SHOP = { name: "Fernhill Deals", email: "deals@fernhill.example" };
const NEWS: ActionInput[] = [{ kind: "categorize", category: "newsletter" }, { kind: "done" }];

let t: TestServer;
let inbox: Inbox;
let mailbox: MemoryMailbox;

/** `count` offers from the shop, the newest first, an hour apart. */
const offers = (count: number, more: Partial<DeliverInput> = {}): DeliverInput[] => Array.from({ length: count }, (_, i) =>
  ({ from: SHOP, subject: `Offer ${i + 1}`, text: "Two for one", date: at(-(i + 1) * HOUR), automated: true, ...more }));

async function connect(history: DeliverInput[], more: { trust?: Inbox["trust"]; address?: string } = {}) {
  ({ inbox, mailbox } = await t.connect({ address: "me@acme.example", agentAccess: true, history: [historyFromKnown, ...history], ...more }));
}

const refused = (work: Promise<unknown>, code: string) => assert.rejects(work, (error) => error instanceof ServiceError && error.code === code);
const fits = async (match: RuleMatch) => {
  const { threads, newest } = await t.server.ruleMatches(t.person, { inboxId: inbox.id, match });
  assert.ok(newest.length === Math.min(threads, 3));
  return [threads, ...newest.map((thread) => thread.subject)];
};
const teach = (then: ActionInput[] = NEWS, match: RuleMatch = { from: SHOP.email }) =>
  t.server.createRule(t.person, { inboxId: inbox.id, text: "Offers from Fernhill are newsletters, archived", match, then });
const apply = (rule: { id: string }, input: ApplyRuleInput = { all: true }) => t.server.applyRule(t.person, rule.id, input);
const act = (thread: Pick<Thread, "id">, action: ActionInput) => t.server.act(t.person, { threadIds: [thread.id], action });
const offer = (n: number) => t.threadBySubject(`Offer ${n}`);
const every = async () => (await t.server.senderThreads(t.person, { inboxId: inbox.id, address: SHOP.email, limit: 200 })).items;

beforeEach(async () => (t = await makeServer()));
afterEach(async () => t.close());

describe("how much mail a match fits", () => {
  test("by address, domain, list, words in the subject, recipient and machine-sent mail", async () => {
    await connect([
      { from: SHOP, subject: "Winter SALE", date: at(-HOUR), automated: true, listId: "Fernhill <deals.fernhill.example>" },
      { from: { email: "Mina@Fernhill.example" }, subject: "Your question", date: at(-2 * HOUR) },
      { from: { email: "post@mail.fernhill.example" }, subject: "Größe jetzt lieferbar", date: at(-3 * HOUR), automated: true, to: [{ email: "Shop@acme.example" }] },
      { from: { email: "deals@notfernhill.example" }, subject: "Not theirs", date: at(-4 * HOUR), automated: true },
    ]);
    assert.deepEqual(await fits({ from: "Deals@fernhill.example" }), [1, "Winter SALE"]);
    assert.deepEqual(await fits({ from: "mina@fernhill.example" }), [1, "Your question"]);
    assert.deepEqual(await fits({ domain: "fernhill.example" }), [3, "Winter SALE", "Your question", "Größe jetzt lieferbar"]);
    assert.deepEqual(await fits({ domain: "mail.fernhill.example" }), [1, "Größe jetzt lieferbar"]);
    assert.deepEqual(await fits({ listId: "Anything <DEALS.fernhill.example>" }), [1, "Winter SALE"]);
    assert.deepEqual(await fits({ subjectContains: "sale" }), [1, "Winter SALE"]);
    assert.deepEqual(await fits({ subjectContains: "GRÖSSE" }), [0], "compared letter by letter, as for new mail");
    assert.deepEqual(await fits({ subjectContains: "GRÖßE" }), [1, "Größe jetzt lieferbar"]);
    assert.deepEqual(await fits({ to: "shop@acme.example" }), [1, "Größe jetzt lieferbar"]);
    assert.deepEqual(await fits({ automated: true, domain: "fernhill.example" }), [2, "Winter SALE", "Größe jetzt lieferbar"]);
    assert.deepEqual(await fits({ automated: false, domain: "fernhill.example" }), [1, "Your question"]);
    assert.deepEqual(await fits({ from: SHOP.email, subjectContains: "spring" }), [0]);
  });

  test("done, screened and stacked mail counts, trashed mail doesn't, and only this inbox's", async () => {
    await connect(offers(5));
    await act(await offer(1), { kind: "done" });
    await act(await offer(2), { kind: "stack", stack: "reply_later" });
    await act(await offer(3), { kind: "trash" });
    const here = inbox;
    await connect(offers(2), { address: "second@acme.example" });
    inbox = here;
    assert.deepEqual(await fits({ from: SHOP.email }), [4, "Offer 1", "Offer 2", "Offer 4"]);
  });

  test("not a thread somebody else or the person wrote in; what a blocked sender wrote is passed over", async () => {
    const pest = { email: "pest@brightfield.example" };
    await connect([
      ...offers(4),
      { from: KNOWN, subject: "Offer 1", threadKey: "one", date: at(-3 * DAY) },
      { from: pest, subject: "Quick call?", date: at(-2 * DAY) },
    ].map((mail) => ({ threadKey: mail.subject, ...mail })));
    await act(await t.threadBySubject("Quick call?"), { kind: "block_sender" });
    mailbox.deliver({ from: KNOWN, subject: "Offer 1", text: "Shall we?", threadKey: "Offer 1" });
    mailbox.deliver({ from: { email: inbox.address }, to: [SHOP], subject: "Offer 2", text: "How much?", outgoing: true, threadKey: "Offer 2", placement: { inInbox: false } });
    mailbox.deliver({ from: pest, subject: "Offer 3", text: "Quick call?", threadKey: "Offer 3" });
    await t.sync(inbox);
    assert.deepEqual(await fits({ from: SHOP.email }), [2, "Offer 3", "Offer 4"]);
    assert.deepEqual(await fits({ automated: true }), [2, "Offer 3", "Offer 4"]);
  });

  test("says when anybody can have an address at the domain", async () => {
    await connect(offers(1, { from: { email: "someone@googlemail.example" } }));
    const anyone = async (match: RuleMatch) => (await t.server.ruleMatches(t.person, { inboxId: inbox.id, match })).anyone;
    const domains = ["gmail.com", "mx.gmail.com", "hotmail.co.uk", "writer.substack.com", "fernhill.example", "news.fernhill.example"];
    assert.deepEqual(await Promise.all(domains.map((domain) => anyone({ domain }))), [true, true, true, true, undefined, undefined]);
    assert.equal(await anyone({ from: "someone@gmail.com" }), undefined, "one person's address");
  });

  test("a match without a field, or with one that means nothing, is refused; so are another's inbox and an agent", async () => {
    await connect(offers(1));
    await refused(t.server.ruleMatches(t.person, { inboxId: inbox.id, match: {} }), "invalid");
    await refused(t.server.ruleMatches(t.person, { inboxId: inbox.id, match: { from: "nobody" } }), "invalid");
    await refused(t.server.ruleMatches(t.person, { inboxId: "inb_nobody", match: { from: SHOP.email } }), "not_found");
    const agent = (await t.agent([inbox.id])).caller;
    await refused(t.server.ruleMatches(agent, { inboxId: inbox.id, match: { from: SHOP.email } }), "needs_person");
  });

  test("more threads than are read at once", async () => {
    await connect(offers(620, { date: at(-HOUR) }));
    assert.equal((await fits({ subjectContains: "offer" }))[0], 620);
    assert.equal((await fits({ subjectContains: "offer 61" }))[0], 11);
  });
});

describe("sorting the mail already here", () => {
  test("every thread that is the rule's mail, recorded as its doing, here and in the mailbox, as one step of undo", async () => {
    await connect(offers(3));
    const before = (await every()).map(content);
    const rule = await teach();
    const heard = listen(t);
    const answer = await apply(rule);
    heard.stop();
    await t.server.whenIdle();
    assert.deepEqual([answer.changed, answer.rule.hits, answer.rule.id], [3, 3, rule.id]);
    assert.deepEqual((await every()).map((thread) => [thread.category, thread.done, thread.categorizedBy, thread.reason]),
      Array(3).fill(["newsletter", true, "rule", rule.text]));
    const records = heard.events.flatMap((event) => (event.type === "action.recorded" ? [event.record] : []));
    assert.deepEqual(records.map(({ action, actor, state, undoable, batch }) => [action.kind, actor, state, undoable, batch]),
      [...Array(3).fill("categorize"), ...Array(3).fill("done")].map((kind) => [kind, { kind: "rule", ruleId: rule.id }, "applied", true, answer.batch]));
    assert.deepEqual(heard.events.flatMap((event) => (event.type === "rule.changed" ? [event.rule.hits] : [])), [3], "told once");
    const placed = () => mailbox.messages().filter((m) => m.from.email === SHOP.email).map(({ placement }) => [placement.category, placement.inInbox]);
    assert.deepEqual(placed(), Array(3).fill(["newsletter", false]));

    assert.deepEqual(await t.server.undoBatch(t.person, answer.batch!), { undone: 6, left: [] });
    await t.server.whenIdle();
    assert.deepEqual((await every()).map(content), before, "exactly as it was, who chose its category included");
    assert.deepEqual(placed().map(([, inInbox]) => inInbox), [true, true, true]);
    assert.equal((await apply(rule)).changed, 3);
    assert.deepEqual((await every()).map(({ done }) => done), [true, true, true], "taking it back brought nothing back by hand");
  });

  test("what a person sorted by hand stays, except the mail they were looking at", async () => {
    await connect(offers(8));
    await act(await offer(1), { kind: "categorize", category: "receipt" });
    await act(await offer(2), { kind: "stack", stack: "set_aside" });
    await act(await offer(3), { kind: "come_back", at: at(DAY) });
    await act(await offer(4), { kind: "done" });
    await act(await offer(4), { kind: "not_done" });
    await act(await offer(5), { kind: "done" });
    await act(await offer(6), { kind: "categorize", category: "receipt" });
    await act(await offer(6), { kind: "stack", stack: "reply_later" });
    const rule = await teach();
    const looking = await offer(6);
    const answer = await apply(rule, { threadIds: [looking.id], all: true });
    const now = await Promise.all([1, 2, 3, 4, 5, 6, 7, 8].map(offer));
    assert.deepEqual(now.map(({ category, done, stack }) => [category, done, stack]), [
      ["receipt", true, undefined],
      ["newsletter", false, "set_aside"],
      ["newsletter", false, undefined],
      ["newsletter", false, undefined],
      ["newsletter", true, undefined],
      ["newsletter", true, undefined],
      ["newsletter", true, undefined],
      ["newsletter", true, undefined],
    ]);
    assert.deepEqual([answer.changed, answer.rule.hits], [8, 8]);
    // Seven put in the category (all but the first), four archived (1, 6, 7 and 8; the fifth was already).
    assert.deepEqual(await t.server.undoBatch(t.person, answer.batch!), { undone: 11, left: [] }, "each thread sorted once");
    const back = await offer(6);
    assert.deepEqual([back.category, back.stack, back.categorizedBy, back.done], ["receipt", "reply_later", "person", false]);
  });

  test("one thread alone, when only that was asked; one that doesn't fit the rule is left alone, trashed ones too", async () => {
    await connect([...offers(3), { from: KNOWN, subject: "Lunch", date: at(-HOUR) }]);
    const rule = await teach(NEWS, { from: SHOP.email, subjectContains: "offer 2" });
    const ids = async (...subjects: string[]) => (await Promise.all(subjects.map((subject) => t.threadBySubject(subject)))).map(({ id }) => id);
    const nothing = await apply(rule, { threadIds: await ids("Offer 1", "Lunch") });
    assert.deepEqual([nothing.changed, nothing.batch, nothing.rule.hits, nothing.rule.version], [0, undefined, 0, rule.version]);
    const [second] = await ids("Offer 2");
    assert.equal((await apply(rule, { threadIds: [second!, second!] })).changed, 1);
    assert.deepEqual((await every()).map(({ done }) => done), [false, true, false]);
    await act({ id: second! }, { kind: "trash" });
    assert.equal((await apply(rule, { threadIds: [second!] })).changed, 0);
  });

  test("the mail at hand is judged by its first message, though others wrote in it", async () => {
    await connect(offers(2).map((mail) => ({ threadKey: mail.subject, ...mail })));
    const first = await t.receive(inbox, { from: KNOWN, subject: "Offer 1", text: "Shall we?", threadKey: "Offer 1" });
    const rule = await teach();
    assert.equal((await apply(rule)).changed, 1, "all of the rule's mail: not the thread Dana wrote in");
    assert.equal((await offer(1)).done, false);
    assert.equal((await apply(rule, { threadIds: [first.id] })).changed, 1);
    assert.equal((await offer(1)).done, true);
  });

  test("nothing comes back from done by a rule that stacks or makes tasks, and both are undone together", async () => {
    await connect(offers(3));
    await act(await offer(1), { kind: "done" });
    const rule = await teach([{ kind: "stack", stack: "reply_later" }, { kind: "task" }]);
    const answer = await apply(rule);
    const look = async () => (await every()).map(({ done, stack, task }) => [done, stack, task?.source]);
    assert.equal(answer.changed, 2);
    assert.deepEqual(await look(), [[true, undefined, undefined], [false, "reply_later", "rule"], [false, "reply_later", "rule"]]);
    assert.deepEqual(await t.server.undoBatch(t.person, answer.batch!), { undone: 4, left: [] });
    assert.deepEqual(await look(), [[true, undefined, undefined], [false, undefined, undefined], [false, undefined, undefined]]);
  });

  test("of two actions on the same part of a thread, the later is undone first", async () => {
    await connect(offers(1));
    const rule = await teach([{ kind: "done" }, { kind: "stack", stack: "set_aside" }]);
    await apply(rule, { threadIds: [(await offer(1)).id] });
    const records = (await t.server.handled(t.person, {})).items.map(({ record }) => record);
    const id = (kind: string) => records.find(({ action }) => action.kind === kind)!.id;
    const look = async () => [(await offer(1)).done, (await offer(1)).stack];
    assert.deepEqual(await look(), [false, "set_aside"]);
    await refused(t.server.undo(t.person, id("done")), "conflict");
    await t.server.undo(t.person, id("stack"));
    assert.deepEqual(await look(), [true, undefined]);
    await t.server.undo(t.person, id("done"));
    assert.deepEqual(await look(), [false, undefined]);
  });

  test("of two actions on different parts, either is undone alone, and the other with the rest", async () => {
    await connect(offers(2));
    const answer = await apply(await teach());
    const one = await offer(1);
    const records = (await t.server.handled(t.person, {})).items.map(({ record }) => record).filter(({ threadId }) => threadId === one.id);
    await t.server.undo(t.person, records.find(({ action }) => action.kind === "categorize")!.id);
    assert.deepEqual([(await offer(1)).category, (await offer(1)).done], ["unknown", true]);
    assert.deepEqual(await t.server.undoBatch(t.person, answer.batch!), { undone: 3, left: [] });
    assert.deepEqual((await every()).map(({ done }) => done), [false, false]);
  });

  test("a thread put back by hand afterwards stays put back when the rule is asked again", async () => {
    await connect(offers(2));
    const rule = await teach([{ kind: "done" }]);
    await apply(rule);
    const records = (await t.server.handled(t.person, {})).items.map(({ record }) => record);
    const one = await offer(1);
    await t.server.undo(t.person, records.find((record) => record.threadId === one.id)!.id);
    assert.equal((await apply(rule)).changed, 0);
    assert.equal((await offer(1)).done, false);
  });

  test("is the person's own wish: applied in an inbox that only suggests, also for a rule an agent made", async () => {
    await connect(offers(2), { trust: "suggest" });
    const agent = (await t.agent([inbox.id])).caller;
    const rule = await t.server.createRule(agent, { inboxId: inbox.id, text: "Offers go", match: { from: SHOP.email }, then: [{ kind: "trash" }] });
    await refused(apply(rule), "conflict");
    await t.server.updateRule(t.person, rule.id, { enabled: true });
    await refused(t.server.applyRule(agent, rule.id, { all: true }), "needs_person");
    assert.equal((await apply(rule)).changed, 2);
    assert.deepEqual(await every(), []);
  });

  test("goes a hundred at a time, others answered in between, and stops once the rule isn't what was asked for", async () => {
    await connect(offers(250));
    const stops: Array<[string, (id: string) => Promise<unknown>]> = [
      ["deleted", (id) => t.server.deleteRule(t.person, id)],
      ["switched off", (id) => t.server.updateRule(t.person, id, { enabled: false })],
      ["changed", (id) => t.server.updateRule(t.person, id, { then: [{ kind: "trash" }] })],
    ];
    for (const [how, stop] of stops) {
      const rule = await teach([{ kind: "read" }]);
      const sorting = apply(rule);
      await stop(rule.id);
      const { changed, batch } = await sorting;
      assert.ok(changed === 100 || changed === 0, `${changed} were changed before it was ${how}`);
      assert.equal((await every()).length, 200, "none thrown away");
      if (batch) await t.server.undoBatch(t.person, batch);
      if (how !== "deleted") await t.server.deleteRule(t.person, rule.id);
    }
    const whole = await apply(await teach([{ kind: "read" }]));
    assert.deepEqual([whole.changed, whole.rule.hits], [250, 250]);
    assert.equal((await t.server.undoBatch(t.person, whole.batch!)).undone, 250);
  });

  test("leaves stored mail where new mail goes, whatever the rule's actions do to each other", async () => {
    for (const then of [
      [{ kind: "stack", stack: "reply_later" }, { kind: "done" }],
      [{ kind: "done" }, { kind: "task" }],
      [{ kind: "task" }, { kind: "done" }],
      [{ kind: "done" }, { kind: "stack", stack: "set_aside" }],
    ] satisfies ActionInput[][]) {
      const shop = { email: `${then.map(({ kind }) => kind).join("-")}@fernhill.example` };
      await connect(offers(1, { from: shop }), { address: `me+${then.map(({ kind }) => kind).join(".")}@acme.example` });
      const rule = await teach(then, { from: shop.email });
      const { changed } = await apply(rule);
      assert.equal(changed, 1);
      const fresh = await t.receive(inbox, { from: shop, subject: "A new one", text: "Two for one", automated: true });
      const stored = (await t.server.senderThreads(t.person, { inboxId: inbox.id, address: shop.email })).items.find(({ id }) => id !== fresh.id)!;
      const look = ({ done, stack, task, reason }: Thread) => [done, stack, task?.source, reason];
      assert.deepEqual(look(stored), look(fresh), rule.then.map(({ kind }) => kind).join(", "));
    }
  });

  test("blocking or letting in a sender reads their mail once, however much of it there is", async () => {
    const other = { name: "Copse", email: "post@copse.example" };
    await connect([...offers(130), ...offers(3, { from: other, automated: false }).map((mail, i) => ({ ...mail, subject: `Offer from Copse ${i + 1}` }))]);
    let read = 0;
    const plain = Sqlite3Client.prototype.execute;
    Sqlite3Client.prototype.execute = function (this: Sqlite3Client, ...args: Parameters<typeof plain>) {
      const statement = args[0] as string | { sql: string };
      if (/from "threads" where [^]*"threads"."sender" = /.test(typeof statement === "string" ? statement : statement.sql)) read += 1;
      return plain.apply(this, args);
    } as typeof plain;
    let result;
    try {
      result = await apply(await teach([{ kind: "block_sender" }], { subjectContains: "offer" }));
    } finally {
      Sqlite3Client.prototype.execute = plain;
    }
    assert.equal(read, 2, "readings of a sender's mail, for 133 threads of two senders");
    const blocked = async () => (await t.server.senders(t.person, {})).items.map((sender) => sender.address).sort();
    assert.deepEqual(await blocked(), [SHOP.email, other.email]);
    assert.equal(result.changed, 2, "one record for each sender, which reaches all of their mail");
    await t.server.undoBatch(t.person, result.batch!);
    assert.deepEqual(await blocked(), []);
  });

  test("an agent that may only suggest is given one proposal for each thread it names, of one sender too", async () => {
    await connect(offers(3), { trust: "suggest" });
    const { caller } = await t.agent([inbox.id]);
    const { records } = await t.server.act(caller, { threadIds: (await every()).map(({ id }) => id), action: { kind: "block_sender" }, reason: "Only offers" });
    assert.deepEqual(records.map(({ state }) => state), ["proposed", "proposed", "proposed"]);
  });

  test("goes on when the app that asked is gone, and the server waits for it", async () => {
    await connect(offers(150));
    const rule = await teach([{ kind: "read" }]);
    const sorting = apply(rule);
    await new Promise((resolve) => setImmediate(resolve));
    await t.server.whenIdle();
    assert.ok((await every()).every(({ unread }) => !unread));
    await sorting;
  });

  test("what can't be asked is refused", async () => {
    await connect(offers(1));
    const rule = await teach();
    await refused(apply(rule, {}), "invalid");
    await refused(apply(rule, { all: false }), "invalid");
    await refused(apply(rule, { threadIds: [] }), "invalid");
    await refused(apply({ id: "rul_nobody" }), "not_found");
    await refused(apply(rule, { threadIds: ["thr_nobody"] }), "not_found");
    await connect([{ ...offers(1)[0]!, subject: "Elsewhere" }], { address: "second@acme.example" });
    await refused(apply(rule, { threadIds: [(await t.threadBySubject("Elsewhere")).id] }), "invalid");
  });
});

describe("over REST", () => {
  const ask = async (method: string, path: string, body?: unknown) => {
    const app = createApp(t.server, { log: t.host.log, scheduler: t.clock });
    const response = await app.request(path, {
      method,
      headers: { authorization: `Bearer ${t.personToken}`, ...(body !== undefined && { "content-type": "application/json" }) },
      ...(body !== undefined && { body: JSON.stringify(body) }),
    });
    return { status: response.status, body: await response.json() as Record<string, unknown> };
  };

  test("the match is in the query, and a field the server doesn't know is refused, never left out", async () => {
    await connect(offers(4));
    const path = `/v1/inboxes/${inbox.id}/rules/matches`;
    const found = await ask("GET", `${path}?from=${SHOP.email}&automated=true&subjectContains=offer%204`);
    assert.deepEqual([found.status, found.body.threads, (found.body.newest as Thread[]).map(({ subject }) => subject)], [200, 1, ["Offer 4"]]);
    assert.equal((await ask("GET", `${path}?from=${SHOP.email}&automated=false`)).body.threads, 0);
    for (const query of ["", "?automated=yes", `?from=${SHOP.email}&replyTo=x`]) assert.equal((await ask("GET", path + query)).status, 400, query);
  });

  test("applying answers how many changed and what undoes them", async () => {
    await connect(offers(2));
    const rule = await teach();
    const { status, body } = await ask("POST", `/v1/rules/${rule.id}/apply`, { all: true });
    assert.deepEqual([status, body.changed, typeof body.batch, (body.rule as { hits: number }).hits], [200, 2, "string", 2]);
    assert.equal((await ask("POST", `/v1/rules/${rule.id}/apply`, {})).status, 400);
  });
});
