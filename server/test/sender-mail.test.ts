// One sender's mail as a whole: how much it is, its threads, and one action for all of it (docs/contract-senders.md).

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { ServiceError, type ActionRecord, type Inbox, type SenderActInput, type SenderRef } from "@usualmail/core";
import { createApp } from "../src/rest/app.ts";
import type { DeliverInput, MemoryMailbox } from "../src/testing/index.ts";
import { at, DAY, HOUR, historyFromKnown, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

const SHOP = { name: "Fernhill Deals", email: "deals@fernhill.example" };

let t: TestServer;
let inbox: Inbox;
let mailbox: MemoryMailbox;
let shop: SenderRef;

/** `count` offers from the shop, the newest first, an hour apart. */
const offers = (count: number, more: Partial<DeliverInput> = {}): DeliverInput[] => Array.from({ length: count }, (_, i) =>
  ({ from: SHOP, subject: `Offer ${i + 1}`, text: "Two for one", date: at(-(i + 1) * HOUR), automated: true, ...more }));

async function connect(history: DeliverInput[], address = "me@acme.example") {
  ({ inbox, mailbox } = await t.connect({ address, agentAccess: true, history: [historyFromKnown, ...history] }));
  shop = { inboxId: inbox.id, address: SHOP.email };
}

const refused = (work: Promise<unknown>, code: string) => assert.rejects(work, (error) => error instanceof ServiceError && error.code === code);
const actOn = (kind: SenderActInput["action"]["kind"]) => t.server.actOnSender(t.person, { ...shop, action: { kind } });
const listed = async () => (await t.server.senderThreads(t.person, { ...shop, limit: 200 })).items;

beforeEach(async () => (t = await makeServer()));
afterEach(async () => t.close());

describe("how much a sender has sent", () => {
  test("counts the threads they began: done, screened and stacked ones too, trashed ones not", async () => {
    await connect(offers(5));
    const [first, second, third] = await listed();
    await t.server.act(t.person, { threadIds: [first!.id], action: { kind: "done" } });
    await t.server.act(t.person, { threadIds: [second!.id], action: { kind: "stack", stack: "reply_later" } });
    await t.server.act(t.person, { threadIds: [third!.id], action: { kind: "trash" } });
    await t.server.act(t.person, { threadIds: [first!.id, second!.id], action: { kind: "read" } });
    assert.deepEqual(await t.server.senderMail(t.person, shop), {
      inboxId: inbox.id,
      address: "deals@fernhill.example",
      name: "Fernhill Deals",
      standing: "let_in",
      threads: 4,
      open: 3,
      unread: 2,
      messages: 4,
      firstAt: "2026-11-16T04:30:00Z",
      lastAt: "2026-11-16T08:30:00Z",
    });
    assert.deepEqual((await listed()).map((thread) => thread.subject), ["Offer 1", "Offer 2", "Offer 4", "Offer 5"]);
  });

  test("the address is compared without case, and each inbox has its own of them", async () => {
    await connect([{ from: { name: "Deals", email: "Deals@Fernhill.EXAMPLE" }, subject: "Shouting", date: at(-HOUR) }, ...offers(1, { date: at(-2 * HOUR) })]);
    const here = shop;
    await connect(offers(3), "second@acme.example");
    const shouted = { ...here, address: " DEALS@fernhill.example " };
    assert.equal((await t.server.senderMail(t.person, shouted)).threads, 2);
    assert.deepEqual((await t.server.senderThreads(t.person, shouted)).items.map((thread) => thread.subject), ["Shouting", "Offer 1"]);
    assert.equal((await t.server.actOnSender(t.person, { ...shouted, action: { kind: "read" } })).changed, 2);
    assert.equal((await t.server.senderMail(t.person, here)).name, "Deals", "the name of their newest mail");
    assert.equal((await t.server.senderMail(t.person, shop)).threads, 3);
  });

  test("a conversation somebody else began isn't theirs, nor are other people's messages in theirs counted", async () => {
    await connect([]);
    const began = await t.receive(inbox, { from: SHOP, subject: "Your order", messageId: "order@fernhill.example", date: at(-5 * HOUR) });
    await t.receive(inbox, { from: KNOWN, subject: "Re: Your order", inReplyTo: "order@fernhill.example", date: at(-4 * HOUR) }).catch(() => undefined);
    await t.receive(inbox, { from: { email: SHOP.email }, subject: "Re: Your order", inReplyTo: "order@fernhill.example", date: at(-3 * HOUR) }).catch(() => undefined);
    await t.receive(inbox, { from: KNOWN, subject: "Lunch", messageId: "lunch@lumen.example", date: at(-2 * HOUR) });
    await t.receive(inbox, { from: SHOP, subject: "Re: Lunch", inReplyTo: "lunch@lumen.example", date: at(-HOUR) }).catch(() => undefined);
    const mail = await t.server.senderMail(t.person, shop);
    assert.deepEqual([mail.threads, mail.messages, mail.firstAt, mail.lastAt], [1, 2, "2026-11-16T04:30:00Z", "2026-11-16T06:30:00Z"]);
    assert.equal(mail.name, "Fernhill Deals", "their newest message with a name");
    assert.deepEqual((await listed()).map((thread) => thread.id), [began.id]);
    await actOn("trash");
    assert.equal((await t.threadBySubject("Lunch")).trashed, false, "somebody else's conversation stays");
  });

  test("says how they stand: new while screened, let in, blocked, and how asking them to stop went", async () => {
    await connect([]);
    const offer = await t.receive(inbox, offers(1)[0]!);
    assert.equal((await t.server.senderMail(t.person, shop)).standing, "new");
    await t.server.act(t.person, { threadIds: [offer.id], action: { kind: "allow_sender" } });
    assert.equal((await t.server.senderMail(t.person, shop)).standing, "let_in");
    await t.server.unsubscribe(t.person, offer.id);
    await t.server.whenIdle();
    await t.server.act(t.person, { threadIds: [offer.id], action: { kind: "block_sender" } });
    const mail = await t.server.senderMail(t.person, shop);
    assert.equal(mail.standing, "blocked");
    assert.equal(mail.unsubscribe?.address, SHOP.email);
    assert.deepEqual([mail.threads, mail.open], [1, 0], "blocked, their mail is done");
  });

  test("an address the inbox never heard from has none; one that isn't an address, or another's inbox, is refused", async () => {
    await connect([]);
    assert.deepEqual(await t.server.senderMail(t.person, { ...shop, address: "nobody@nowhere.example" }), {
      inboxId: inbox.id, address: "nobody@nowhere.example", standing: "new", threads: 0, open: 0, unread: 0, messages: 0, firstAt: null, lastAt: null,
    });
    await refused(t.server.senderMail(t.person, { ...shop, address: "nobody" }), "invalid");
    await refused(t.server.senderMail(t.person, { inboxId: "inb_nobody", address: SHOP.email }), "not_found");
    await refused(t.server.senderThreads(t.person, { inboxId: "inb_nobody", address: SHOP.email }), "not_found");
    await refused(t.server.actOnSender(t.person, { inboxId: "inb_nobody", address: SHOP.email, action: { kind: "done" } }), "not_found");
  });

  test("is a person's: an agent is told so, even for an inbox it may read", async () => {
    await connect(offers(2));
    const agent = (await t.agent([inbox.id])).caller;
    await refused(t.server.senderMail(agent, shop), "needs_person");
    await refused(t.server.senderThreads(agent, shop), "needs_person");
    await refused(t.server.actOnSender(agent, { ...shop, action: { kind: "done" } }), "needs_person");
  });

  test("its threads come a page at a time, newest first", async () => {
    await connect(offers(5));
    const first = await t.server.senderThreads(t.person, { ...shop, limit: 2 });
    const second = await t.server.senderThreads(t.person, { ...shop, limit: 2, cursor: first.nextCursor! });
    const third = await t.server.senderThreads(t.person, { ...shop, limit: 2, cursor: second.nextCursor! });
    assert.deepEqual([first, second, third].map((page) => page.items.map((thread) => thread.subject)), [["Offer 1", "Offer 2"], ["Offer 3", "Offer 4"], ["Offer 5"]]);
    assert.equal(third.nextCursor, undefined);
    await refused(t.server.senderThreads(t.person, { ...shop, limit: 0 }), "invalid");
  });
});

describe("one action for all of a sender's mail", () => {
  test("marks done every thread that isn't, each with its own record in one batch, here and in the mailbox", async () => {
    await connect(offers(4));
    const [first] = await listed();
    await t.server.act(t.person, { threadIds: [first!.id], action: { kind: "done" } });
    await t.server.whenIdle();
    const heard = listen(t);
    const answer = await actOn("done");
    heard.stop();
    assert.equal(answer.changed, 3);
    assert.deepEqual([answer.sender.threads, answer.sender.open], [4, 0]);
    const records = heard.events.flatMap((event) => (event.type === "action.recorded" ? [event.record] : []));
    assert.deepEqual(records.map((record) => [record.action.kind, record.state, record.undoable, record.batch, record.actor.kind]),
      Array.from({ length: 3 }, () => ["done", "applied", true, answer.batch, "person"]));
    assert.deepEqual(heard.events.flatMap((event) => (event.type === "thread.changed" ? [event.thread.subject] : [])), ["Offer 2", "Offer 3", "Offer 4"], "the newest first");
    assert.ok((await listed()).every((thread) => thread.done));
    await t.server.whenIdle();
    assert.ok(mailbox.messages().filter((message) => message.from.email === SHOP.email).every((message) => !message.placement.inInbox));

    assert.deepEqual(await t.server.undoBatch(t.person, answer.batch!), { undone: 3, left: [] });
    assert.deepEqual((await listed()).map((thread) => thread.done), [true, false, false, false], "what was done before stays done");
    await t.server.whenIdle();
    assert.equal(mailbox.messages().filter((message) => message.from.email === SHOP.email && message.placement.inInbox).length, 3);
  });

  test("reads the unread, trashes all, and leaves the sender's standing alone", async () => {
    await connect(offers(3));
    const [first] = await listed();
    await t.server.act(t.person, { threadIds: [first!.id], action: { kind: "read" } });
    const read = await actOn("read");
    assert.deepEqual([read.changed, read.sender.unread, read.sender.open], [2, 0, 3]);
    await t.server.act(t.person, { threadIds: [first!.id], action: { kind: "done" } });
    const gone = await actOn("trash");
    assert.deepEqual([gone.changed, gone.sender.threads, gone.sender.messages, gone.sender.lastAt, gone.sender.standing], [3, 0, 0, null, "let_in"], "done ones too");
    assert.deepEqual(await listed(), []);
    await t.server.whenIdle();
    assert.ok(mailbox.messages().filter((message) => message.from.email === SHOP.email).every((message) => message.placement.trashed));
    assert.deepEqual(await t.server.undoBatch(t.person, gone.batch!), { undone: 3, left: [] });
    assert.deepEqual((await listed()).map((thread) => [thread.trashed, thread.done, thread.unread]), [[false, true, false], [false, false, false], [false, false, false]]);
  });

  test("with nothing to change there is no batch; any other action is invalid", async () => {
    await connect(offers(2));
    await actOn("done");
    const again = await actOn("done");
    assert.deepEqual([again.changed, "batch" in again], [0, false]);
    for (const action of [{ kind: "stack", stack: "reply_later" }, { kind: "block_sender" }, { kind: "categorize", category: "newsletter" }, { kind: "done", more: true }]) {
      await refused(t.server.actOnSender(t.person, { ...shop, action } as unknown as SenderActInput), "invalid");
    }
  });

  test("hundreds go a hundred at a time: other calls are answered in between, and mail that comes meanwhile is left alone", async () => {
    await connect(offers(250, { seen: false }));
    let ended = false;
    const work = actOn("done").finally(() => (ended = true));
    const heard = listen(t);
    // Asked while it runs, a small action doesn't wait for all of it.
    const dana = await t.threadBySubject("Earlier conversation");
    const other = await t.server.act(t.person, { threadIds: [dana.id], action: { kind: "stack", stack: "reply_later" } });
    assert.equal(other.records.length, 1);
    // The last of them, not reached yet: one trashed and one archived by somebody else is neither changed nor counted.
    const [binned, archived] = [await t.threadBySubject("Offer 250"), await t.threadBySubject("Offer 249")];
    await t.server.act(t.person, { threadIds: [binned.id], action: { kind: "trash" } });
    await t.server.act(t.person, { threadIds: [archived.id], action: { kind: "done" } });
    assert.equal(ended, false, "answered before the whole of it was");
    mailbox.deliver({ from: SHOP, subject: "One more offer", date: at(0) });
    await t.server.syncInbox(t.person, inbox.id);
    const answer = await work;
    await t.server.whenIdle();
    heard.stop();
    assert.equal(answer.changed, 248);
    assert.equal((await t.threadBySubject("One more offer")).done, false);
    const changed = heard.events.flatMap((event) => (event.type === "action.recorded" && event.record.batch === answer.batch ? [event.record.threadId] : []));
    assert.equal(new Set(changed).size, 248);

    const back = t.server.undoBatch(t.person, answer.batch!);
    assert.deepEqual(await back, { undone: 248, left: [] });
    assert.equal((await t.server.senderMail(t.person, shop)).open, 249);
  });

  test("what the mailbox refuses is put back, thread by thread; the rest stands", async () => {
    await connect(offers(4));
    const second = mailbox.messages().find((message) => message.subject === "Offer 2")!.ref;
    mailbox.refuse = (op) => (op.ref === second ? "Message is on hold" : undefined);
    const { batch } = await actOn("trash");
    await t.server.whenIdle();
    assert.deepEqual((await listed()).map((thread) => thread.subject), ["Offer 2"]);
    const failed = (await t.server.handled(t.person, { attentionOnly: true })).items;
    assert.deepEqual(failed.map((item) => [item.thread.subject, item.record.state, item.record.error, item.record.batch]), [["Offer 2", "failed", "Message is on hold", batch]]);
    mailbox.refuse = null;
    assert.deepEqual(await t.server.undoBatch(t.person, batch!), { undone: 3, left: [] });
  });

  test("a paused inbox changes here at once, and in the mailbox once it is resumed", async () => {
    await connect(offers(3));
    await t.server.updateInbox(t.person, inbox.id, { paused: true });
    await t.server.whenIdle();
    assert.equal((await actOn("done")).changed, 3);
    await t.server.whenIdle();
    const inInbox = () => mailbox.messages().filter((message) => message.from.email === SHOP.email && message.placement.inInbox).length;
    assert.equal(inInbox(), 3);
    await t.server.updateInbox(t.person, inbox.id, { paused: false });
    await t.server.whenIdle();
    assert.equal(inInbox(), 0);
  });

  test("ends quietly when the inbox is removed while it runs", async () => {
    await connect(offers(250));
    const work = actOn("done");
    await t.server.removeInbox(t.person, inbox.id);
    const answer = await work;
    assert.ok(answer.changed < 250, `${answer.changed} changed before the inbox went`);
    assert.equal(answer.sender.threads, 0);
    await t.server.whenIdle();
    assert.deepEqual(t.errors, []);
  });

  test("older mail the mailbox holds and the server never took is left alone", async () => {
    await connect([...offers(2), ...offers(1, { subject: "Ancient offer", date: at(-90 * DAY) })]);
    assert.equal((await t.server.senderMail(t.person, shop)).threads, 2);
    await actOn("trash");
    await t.server.whenIdle();
    assert.equal(mailbox.messages().find((message) => message.subject === "Ancient offer")!.placement.trashed, false);
  });
});

describe("over HTTP", () => {
  /** Calls as a person's device, or as whoever holds `token`. */
  async function http(method: string, path: string, body?: unknown, token = t.personToken) {
    const app = createApp(t.server, { scheduler: t.clock, log: t.host.log });
    const response = await app.request(path, {
      method,
      headers: { authorization: `Bearer ${token}`, ...(body !== undefined && { "content-type": "application/json" }) },
      ...(body !== undefined && { body: JSON.stringify(body) }),
    });
    // Checked field by field.
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    return { status: response.status, body: await response.json() as any };
  }
  const query = (ref: Partial<SenderRef>, more = {}) => new URLSearchParams({ ...ref, ...more }).toString();

  test("how much, the threads a page at a time, one action for all of it, and its undo", async () => {
    await connect(offers(3));
    const mail = await http("GET", `/v1/senders/mail?${query(shop)}`);
    assert.deepEqual([mail.status, mail.body.threads, mail.body.open], [200, 3, 3]);
    const page = await http("GET", `/v1/senders/threads?${query(shop, { limit: "2" })}`);
    assert.deepEqual([page.status, page.body.items.length], [200, 2]);
    const rest = await http("GET", `/v1/senders/threads?${query(shop, { limit: "2", cursor: page.body.nextCursor })}`);
    assert.deepEqual([rest.body.items.length, rest.body.nextCursor], [1, undefined]);

    const done = await http("POST", "/v1/senders/actions", { ...shop, action: { kind: "done" } });
    assert.deepEqual([done.status, done.body.changed, done.body.sender.open], [200, 3, 0]);
    assert.match(done.body.batch, /^bat_/);
    assert.deepEqual(await http("POST", "/v1/actions/undo", { batch: done.body.batch }), { status: 200, body: { undone: 3, left: [] } });
    const blocked = await http("POST", "/v1/senders/block", shop);
    assert.deepEqual([blocked.status, blocked.body.records.map((record: ActionRecord) => record.action.kind), blocked.body.threads.length], [200, ["block_sender"], 3]);
  });

  test("says what is wrong with what it was asked", async () => {
    await connect(offers(1));
    assert.equal((await http("GET", `/v1/senders/mail?${query({ inboxId: inbox.id })}`)).status, 400);
    assert.equal((await http("GET", `/v1/senders/mail?${query({ address: SHOP.email })}`)).status, 400);
    assert.equal((await http("GET", `/v1/senders/threads?${query(shop, { limit: "many" })}`)).status, 400);
    assert.equal((await http("POST", "/v1/senders/actions", { ...shop, action: { kind: "unread" } })).status, 400);
    assert.equal((await http("POST", "/v1/senders/actions", { ...shop })).status, 400);
    assert.equal((await http("POST", "/v1/actions/undo", {})).status, 400);
    assert.equal((await http("POST", "/v1/actions/undo", { batch: "bat_nope" })).status, 404);
  });

  test("an agent is told that it needs a person", async () => {
    await connect(offers(1));
    const { token } = await t.agent([inbox.id]);
    for (const answer of [
      await http("GET", `/v1/senders/mail?${query(shop)}`, undefined, token),
      await http("GET", `/v1/senders/threads?${query(shop)}`, undefined, token),
      await http("POST", "/v1/senders/actions", { ...shop, action: { kind: "done" } }, token),
      await http("POST", "/v1/senders/block", shop, token),
    ]) assert.deepEqual([answer.status, answer.body.error.code], [403, "needs_person"]);
  });
});
