// What one call did to several threads: its records share a `batch`, and `undoBatch` takes back what is left of it
// (docs/contract.md, "Actions and undo").

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { ServiceError, type ActionInput, type Inbox, type Thread } from "@usualmail/core";
import type { MemoryMailbox } from "../src/testing/index.ts";
import { at, content, DAY, HOUR, historyFromKnown, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

let t: TestServer;
let inbox: Inbox;
let mailbox: MemoryMailbox;
beforeEach(async () => {
  t = await makeServer();
  ({ inbox, mailbox } = await t.connect({ address: "me@acme.example", agentAccess: true, history: [historyFromKnown] }));
});
afterEach(async () => t.close());

/** `count` threads from someone let in, named "One", "Two" and so on. */
async function threads(count: number, where: Inbox = inbox): Promise<Thread[]> {
  const names = ["One", "Two", "Three", "Four", "Five"].slice(0, count);
  const out: Thread[] = [];
  for (const [i, subject] of names.entries()) out.push(await t.receive(where, { from: KNOWN, subject: `${subject} for ${where.name}`, text: "Hello", date: at(-(9 - i) * HOUR) }));
  return out;
}

const act = (ids: string[], action: ActionInput) => t.server.act(t.person, { threadIds: ids, action });
const now = async (id: string) => (await t.server.thread(t.person, id)).thread;
const idsOf = (list: Thread[]) => list.map((thread) => thread.id);
const refused = (work: Promise<unknown>, code: string) => assert.rejects(work, (error) => error instanceof ServiceError && error.code === code);

describe("a call on several threads", () => {
  test("leaves one in the trash or gone from the mailbox as it is and does the rest; with none left it is refused", async () => {
    const [kept, binned, gone, second] = await threads(4);
    await act([binned!.id], { kind: "trash" });
    await t.server.whenIdle();
    mailbox.remove(mailbox.messages().find((message) => message.subject === gone!.subject)!.ref);
    await t.sync(inbox);
    const before = await Promise.all([binned!, gone!].map((thread) => now(thread.id)));
    const { records, threads: answered } = await act([binned!.id, kept!.id, gone!.id, second!.id], { kind: "categorize", category: "newsletter" });
    assert.deepEqual(records.map((record) => record.threadId), [kept!.id, second!.id]);
    assert.deepEqual(answered.map((thread) => thread.id), [binned!.id, kept!.id, gone!.id, second!.id]);
    assert.deepEqual(await Promise.all([binned!, gone!].map((thread) => now(thread.id))), before);
    assert.deepEqual([(await now(kept!.id)).category, (await now(second!.id)).category], ["newsletter", "newsletter"]);
    await refused(act([binned!.id, gone!.id], { kind: "done" }), "conflict");
    // The trash itself reaches a thread that is there already, and changes nothing about it.
    assert.deepEqual((await act([binned!.id, kept!.id], { kind: "trash" })).records.map((record) => record.threadId), [kept!.id]);
  });

  test("is refused whole when the action can't be done to one of them: nothing changes", async () => {
    const [theirs] = await threads(1);
    mailbox.deliver({ from: { email: "me@acme.example" }, to: [KNOWN], subject: "Lunch on Friday?", text: "Any time.", outgoing: true });
    await t.sync(inbox);
    const own = (await t.server.search(t.person, { q: "lunch friday" })).items[0]!;
    assert.equal(own.sender, undefined);
    await refused(act([theirs!.id, own.id], { kind: "block_sender" }), "invalid");
    await refused(act([theirs!.id, own.id], { kind: "come_back", at: at(-HOUR) }), "invalid");
    assert.deepEqual([(await now(theirs!.id)).done, (await now(theirs!.id)).comeBackAt], [false, undefined]);
    assert.deepEqual((await t.server.senders(t.person, {})).items, []);
  });

  test("takes two hundred at most", async () => {
    const many = Array.from({ length: 201 }, (_, i) => `thr_${i}`);
    await refused(act(many, { kind: "done" }), "invalid");
    await refused(act(many.slice(1), { kind: "done" }), "not_found");
    await refused(t.server.approve(t.person, many), "invalid");
  });

  test("offers to teach what was done to the first", async () => {
    const shop = await t.receive(inbox, { from: { email: "shop@market.example" }, subject: "Sale" });
    const [other] = await threads(1);
    const { teach, records } = await act([shop.id, other!.id], { kind: "categorize", category: "newsletter" });
    assert.deepEqual([teach!.rule.match, teach!.fromActionId], [{ from: "shop@market.example" }, records[0]!.id]);
  });
});

describe("a batch", () => {
  test("is shared by the records of a call on several threads, and a call on one thread has none", async () => {
    const [one, two, three] = await threads(3);
    const together = await act([one!.id, two!.id], { kind: "done" });
    const [first, second] = together.records;
    assert.match(first!.batch!, /^bat_/);
    assert.equal(second!.batch, first!.batch);
    const alone = await act([three!.id], { kind: "done" });
    assert.equal("batch" in alone.records[0]!, false);
    // Of two threads named, only one changes: it is still a call on several.
    const again = await act([one!.id, three!.id], { kind: "read" });
    assert.equal(new Set(again.records.map((record) => record.batch)).size, 1);
    assert.notEqual(again.records[0]!.batch, first!.batch);
  });

  test("is undone in one call: every thread as the action found it, its record undone, and events for both", async () => {
    const list = await threads(3);
    await act([list[0]!.id], { kind: "stack", stack: "set_aside" });
    await act([list[1]!.id], { kind: "come_back", at: at(2 * DAY) });
    await act([list[2]!.id], { kind: "categorize", category: "newsletter" });
    const actions: ActionInput[] = [
      { kind: "done" },
      { kind: "read" },
      { kind: "stack", stack: "reply_later" },
      { kind: "come_back", at: at(3 * DAY), ifNoReply: true },
      { kind: "task" },
      { kind: "trash" },
    ];
    const places = () => mailbox.messages().map((message) => [message.subject, message.placement, message.seen]);
    for (const action of actions) {
      await t.server.whenIdle();
      const before = await Promise.all(list.map((thread) => now(thread.id)));
      const placed = places();
      const { records } = await act(idsOf(list), action);
      assert.equal(records.length, 3, action.kind);
      await t.server.whenIdle();
      const heard = listen(t);
      const answer = await t.server.undoBatch(t.person, records[0]!.batch!);
      heard.stop();
      assert.deepEqual(answer, { undone: 3, left: [] }, action.kind);
      const after = await Promise.all(list.map((thread) => now(thread.id)));
      assert.deepEqual(after.map(content), before.map(content), action.kind);
      const told = heard.events.flatMap((event) => (event.type === "action.recorded" ? [[event.record.id, event.record.state, event.record.undoable]] : []));
      assert.deepEqual(told, [...records].reverse().map((record) => [record.id, "undone", false]), `${action.kind}: the newest first`);
      const sent = heard.events.flatMap((event) => (event.type === "thread.changed" ? [event.thread] : []));
      assert.deepEqual(sent.toSorted((a, b) => (a.id < b.id ? -1 : 1)), after.toSorted((a, b) => (a.id < b.id ? -1 : 1)), action.kind);
      await t.server.whenIdle();
      assert.deepEqual(places(), placed, `${action.kind}: back where it was in the mailbox too`);
    }
  });

  test("undone, a category is decided by whoever undid it, as when one is undone alone", async () => {
    const list = await threads(2);
    const { records } = await act(idsOf(list), { kind: "categorize", category: "newsletter" });
    await t.server.undoBatch(t.person, records[0]!.batch!);
    for (const thread of list) {
      const after = await now(thread.id);
      assert.deepEqual([after.category, after.categorizedBy], ["unknown", "person"]);
    }
  });

  test("leaves a thread something later changed, and names it; what was undone already or refused by the mailbox is in neither", async () => {
    const [changed, undone, failed, read, plain] = await threads(5);
    mailbox.refuse = (op) => (op.ref === mailbox.messages().find((message) => message.subject === failed!.subject)!.ref ? "Read-only folder" : undefined);
    const { records } = await act(idsOf([changed!, undone!, failed!, read!, plain!]), { kind: "done" });
    const batch = records[0]!.batch!;
    await t.server.whenIdle();
    mailbox.refuse = null;
    assert.equal((await now(failed!.id)).done, false, "put back when the mailbox refused");
    await t.server.undo(t.person, records[1]!.id);
    await act([changed!.id], { kind: "stack", stack: "reply_later" });
    // Another part of the thread: the archive can still be undone.
    await act([read!.id], { kind: "read" });

    assert.deepEqual(await t.server.undoBatch(t.person, batch), { undone: 2, left: [changed!.id] });
    const after = Object.fromEntries(await Promise.all([changed, undone, failed, read, plain].map(async (thread) => [thread!.subject.split(" ")[0], await now(thread!.id)])));
    assert.deepEqual([after.One.done, after.One.stack], [false, "reply_later"]);
    assert.deepEqual([after.Two.done, after.Three.done, after.Four.done, after.Five.done], [false, false, false, false]);
    assert.equal(after.Four.unread, false, "still read");
    assert.deepEqual(await t.server.undoBatch(t.person, batch), { undone: 0, left: [changed!.id] }, "again: nothing more to take back");
  });

  test("leaves a thread that is gone from the mailbox", async () => {
    const [gone, here] = await threads(2);
    const { records } = await act([gone!.id, here!.id], { kind: "done" });
    await t.server.whenIdle();
    mailbox.remove(mailbox.messages().find((message) => message.subject === gone!.subject)!.ref);
    await t.sync(inbox);
    assert.deepEqual(await t.server.undoBatch(t.person, records[0]!.batch!), { undone: 1, left: [gone!.id] });
    assert.equal((await now(here!.id)).done, false);
    // Undone alone, the record is, and nothing becomes of the thread.
    const before = await now(gone!.id);
    assert.equal((await t.server.undo(t.person, records[0]!.id)).records[0]!.state, "undone");
    assert.deepEqual(await now(gone!.id), before);
  });

  test("of blocks puts each sender back, with every thread the block changed", async () => {
    const from = (n: number) => ({ email: `shop${n}@market.example` });
    const [a1, a2, b1] = [
      await t.receive(inbox, { from: from(1), subject: "First sale", date: at(-5 * HOUR) }),
      await t.receive(inbox, { from: from(1), subject: "Second sale", date: at(-4 * HOUR) }),
      await t.receive(inbox, { from: from(2), subject: "Other sale", date: at(-3 * HOUR) }),
    ];
    const { records, threads: changed } = await act([a1.id, a2.id, b1.id], { kind: "block_sender" });
    assert.deepEqual(records.map((record) => record.threadId), [a1.id, b1.id], "one record a sender: blocking them again changes nothing");
    assert.ok(changed.every((thread) => thread.done));
    assert.equal((await t.server.senders(t.person, {})).items.length, 2);
    assert.deepEqual(await t.server.undoBatch(t.person, records[0]!.batch!), { undone: 2, left: [] });
    assert.equal((await t.server.senders(t.person, {})).items.length, 0);
    for (const { id } of [a1, a2, b1]) assert.equal((await now(id)).done, false);
  });

  test("of blocks puts back a sender whose thread is gone from the mailbox, and leaves that thread be", async () => {
    const list = [];
    for (const n of [1, 2]) list.push(await t.receive(inbox, { from: { email: `shop${n}@market.example` }, subject: `Sale ${n}`, date: at(-n * HOUR) }));
    const { records } = await act(idsOf(list), { kind: "block_sender" });
    await t.server.whenIdle();
    mailbox.remove(mailbox.messages().find((message) => message.subject === "Sale 1")!.ref);
    await t.sync(inbox);
    const heard = listen(t);
    assert.deepEqual(await t.server.undoBatch(t.person, records[0]!.batch!), { undone: 2, left: [] });
    heard.stop();
    assert.deepEqual((await t.server.senders(t.person, {})).items, []);
    assert.deepEqual(heard.events.flatMap((event) => (event.type === "thread.changed" ? [event.thread.id] : [])), [list[1]!.id]);
  });

  test("a proposal in it never applied, so there is nothing to take back", async () => {
    const strict = (await t.connect({ address: "strict@acme.example", trust: "suggest", agentAccess: true, history: [historyFromKnown] })).inbox;
    const list = [...await threads(1), ...await threads(1, strict)];
    const agent = await t.agent([inbox.id, strict.id]);
    const { records } = await t.server.act(agent.caller, { threadIds: idsOf(list), action: { kind: "done" } });
    assert.deepEqual(records.map((record) => [record.threadId, record.state]), [[list[0]!.id, "applied"], [list[1]!.id, "proposed"]], "in the order named");
    assert.equal(records[1]!.batch, records[0]!.batch);
    await refused(t.server.undoBatch(agent.caller, records[0]!.batch!), "needs_person");
    assert.equal((await now(list[0]!.id)).done, true, "none is undone when one may not be");
    assert.deepEqual(await t.server.undoBatch(t.person, records[0]!.batch!), { undone: 1, left: [] });
    assert.deepEqual((await t.server.handled(t.person, { states: ["proposed"] })).items.map((item) => item.record.id), [records[1]!.id], "still proposed");
  });

  test("may be undone by an agent that could have done it, and only when it sees all of it", async () => {
    const other = (await t.connect({ address: "other@acme.example", agentAccess: true, history: [historyFromKnown] })).inbox;
    const list = [...await threads(2), ...await threads(1, other)];
    const both = await act(idsOf(list), { kind: "done" });
    const agent = await t.agent([inbox.id]);
    await refused(t.server.undoBatch(agent.caller, both.records[0]!.batch!), "not_found");
    assert.equal((await now(list[0]!.id)).done, true);
    const theirs = await t.server.act(agent.caller, { threadIds: idsOf(list.slice(0, 2)), action: { kind: "stack", stack: "reply_later" } });
    assert.deepEqual(await t.server.undoBatch(agent.caller, theirs.records[0]!.batch!), { undone: 2, left: [] });
    const trashed = await act(idsOf(list.slice(0, 2)), { kind: "trash" });
    await refused(t.server.undoBatch(agent.caller, trashed.records[0]!.batch!), "needs_person");
  });

  test("nobody made is not found, and one that isn't a name is invalid", async () => {
    await refused(t.server.undoBatch(t.person, "bat_nobody"), "not_found");
    await refused(t.server.undoBatch(t.person, ""), "invalid");
    await refused(t.server.undoBatch(t.person, undefined as unknown as string), "invalid");
  });

  test("is refused whole when the caller can't see one of its threads: nothing changes", async () => {
    const [one] = await threads(1);
    await refused(act([one!.id, "thr_nowhere"], { kind: "done" }), "not_found");
    assert.equal((await now(one!.id)).done, false);
  });
});
