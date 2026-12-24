// A rule sorts mail that joins a thread like the first, when the whole thread is its mail, and leaves alone what a person
// sorted by hand (docs/contract-rules.md).

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import type { ActionInput, ActionRecord, Inbox, Rule, RuleMatch, Thread } from "@usualmail/core";
import type { DeliverInput, MemoryMailbox } from "../src/testing/index.ts";
import { at, DAY, historyFromKnown, HOUR, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

const SHOP = { name: "Parcelway", email: "updates@parcelway.example" };
const PARCEL: DeliverInput = { from: SHOP, subject: "Your parcel is on its way", text: "It arrives tomorrow.", automated: true, threadKey: "parcel" };
const ARCHIVE: ActionInput[] = [{ kind: "done" }];

let t: TestServer;
let inbox: Inbox;
let mailbox: MemoryMailbox;

async function connect(kind: "imap" | "gmail" = "imap", trust: Inbox["trust"] = "act_with_undo") {
  ({ inbox, mailbox } = await t.connect({ address: "me@acme.example", trust, agentAccess: true, history: [historyFromKnown], mailbox: { kind } }));
}

const teach = (then: ActionInput[], match: RuleMatch = { from: SHOP.email }, text = "Mail from Parcelway") =>
  t.server.createRule(t.person, { inboxId: inbox.id, text, match, then });
const act = (thread: Pick<Thread, "id">, action: ActionInput) => t.server.act(t.person, { threadIds: [thread.id], action });
const hits = async (rule: Rule) => (await t.server.listRules(t.person, inbox.id)).find(({ id }) => id === rule.id)!.hits;
/** More mail in the parcel's thread, a minute after the last. */
const more = async (input: Partial<DeliverInput> = {}) => {
  t.clock.advance(60_000);
  return t.receive(inbox, { ...PARCEL, date: at(t.clock.now() - Date.parse(at(0))), ...input });
};
const recorded = (events: ReturnType<typeof listen>["events"]): ActionRecord[] => events.flatMap((event) => (event.type === "action.recorded" ? [event.record] : []));

beforeEach(async () => (t = await makeServer()));
afterEach(async () => t.close());

describe("mail that joins a thread that is all a rule's mail", () => {
  for (const kind of ["imap", "gmail"] as const) {
    test(`is archived like the first, here and in the mailbox (${kind})`, async () => {
      await connect(kind);
      const rule = await teach(ARCHIVE);
      const first = await t.receive(inbox, PARCEL);
      assert.equal(first.done, true);
      const heard = listen(t);
      const second = await more();
      heard.stop();
      assert.equal(second.id, first.id, "the same thread");
      assert.deepEqual([second.messageCount, second.done, second.unread], [2, true, true]);
      assert.deepEqual(recorded(heard.events).filter(({ state }) => state === "applied").at(-1)!.actor, { kind: "rule", ruleId: rule.id });
      assert.ok(!heard.events.some((event) => event.type === "thread.changed" && !event.thread.done), "nobody sees it come back in between");
      assert.deepEqual(mailbox.messages().filter((m) => m.from.email === SHOP.email).map((m) => m.placement.inInbox), [false, false]);
      assert.equal(await hits(rule), 1, "one thread");
      assert.ok(!heard.events.some((event) => event.type === "rule.changed"), "nothing about the rule changed");
    });
  }

  test("every action of the rule is done again, and its text says why", async () => {
    await connect();
    await teach([{ kind: "categorize", category: "notification" }, { kind: "read" }, { kind: "stack", stack: "reply_later" }]);
    const first = await t.receive(inbox, PARCEL);
    await act(first, { kind: "done" });
    const second = await more();
    assert.deepEqual([second.category, second.unread, second.stack, second.done, second.reason], ["notification", false, "reply_later", false, "Mail from Parcelway"]);
  });

  test("a rule made after the thread sorts it too, and counts it once", async () => {
    await connect();
    const first = await t.receive(inbox, { ...PARCEL, from: { ...SHOP } });
    assert.deepEqual([first.done, first.category], [false, "unknown"]);
    const rule = await teach([{ kind: "categorize", category: "notification" }, { kind: "done" }]);
    const heard = listen(t);
    const second = await more();
    heard.stop();
    assert.deepEqual([second.category, second.done, second.categorizedBy, second.reason], ["notification", true, "rule", "Mail from Parcelway"]);
    assert.equal(await hits(rule), 1);
    assert.deepEqual(heard.events.flatMap((event) => (event.type === "rule.changed" ? [event.rule.hits] : [])), [1]);
    await more();
    assert.equal(await hits(rule), 1, "the same thread again");
  });

  test("counts a thread once also when there was nothing left to do", async () => {
    await connect();
    const rule = await teach([{ kind: "read" }]);
    await t.receive(inbox, { ...PARCEL, seen: true });
    assert.equal(await hits(rule), 1);
    await more({ seen: true });
    assert.equal(await hits(rule), 1);
  });

  test("the AI isn't asked at once about mail a rule put away", async () => {
    await connect();
    await t.aiOn();
    await teach(ARCHIVE);
    await t.receive(inbox, PARCEL);
    t.models.requests.length = 0;
    await more();
    assert.equal(t.models.requests.length, 0);
  });

  test("raises no alert, unless the person wants one for whatever that sender writes", async () => {
    await connect();
    await teach(ARCHIVE, { from: KNOWN.email });
    const note: Partial<DeliverInput> = { from: KNOWN, automated: false, threadKey: "note", subject: "A note" };
    await more(note);
    const heard = listen(t);
    const raised = () => heard.events.flatMap((event) => (event.type === "alert.raised" ? [event.alert.kind] : []));
    await more(note);
    assert.deepEqual(raised(), [], "a person's mail, away before anyone was told");
    await t.server.setAlertSender(t.person, { inboxId: inbox.id, address: KNOWN.email, alerts: "always" });
    await more(note);
    assert.deepEqual(raised(), ["sender"]);
    // The AI has nothing to say about mail that is away: nothing waits for it.
    await t.aiOn();
    await more(note);
    assert.deepEqual(raised(), ["sender", "sender"]);
    heard.stop();
  });

  test("a rule an agent made is held to the inbox's trust, and proposes the same thing once", async () => {
    await connect("imap", "suggest");
    const agent = (await t.agent([inbox.id])).caller;
    const rule = await t.server.createRule(agent, { inboxId: inbox.id, text: "Parcels go", match: { from: SHOP.email }, then: ARCHIVE });
    await t.server.updateRule(t.person, rule.id, { enabled: true });
    const first = await t.receive(inbox, PARCEL);
    await more();
    const proposed = (await t.server.handled(t.person, { states: ["proposed"] })).items.map(({ record }) => record);
    assert.deepEqual(proposed.map(({ threadId, action }) => [threadId, action.kind]), [[first.id, "done"]]);
    assert.equal((await t.server.thread(t.person, first.id)).thread.done, false);
  });

  test("in Gmail, one thrown away by a rule is thrown away again; its older mail stays in the trash", async () => {
    await connect("gmail");
    await teach([{ kind: "trash" }]);
    const first = await t.receive(inbox, PARCEL).catch(() => undefined);
    assert.equal(first, undefined, "thrown away, a search doesn't find it");
    mailbox.deliver({ ...PARCEL, date: at(HOUR) });
    await t.sync(inbox);
    assert.deepEqual(mailbox.messages().filter((m) => m.from.email === SHOP.email).map((m) => m.placement.trashed), [true, true]);
    assert.deepEqual((await t.server.home(t.person, {})).items.filter((thread) => thread.subject === PARCEL.subject), []);
  });
});

describe("no rule sorts", () => {
  test("a thread somebody else wrote in: their mail stays in sight, and so does what comes after it", async () => {
    await connect();
    await teach(ARCHIVE);
    await t.receive(inbox, PARCEL);
    const answered = await more({ from: KNOWN, text: "Can you take it in for me?", automated: false });
    assert.deepEqual([answered.done, answered.messageCount], [false, 2]);
    assert.equal((await more()).done, false, "archiving it would hide Dana's question");
  });

  test("a thread somebody else wrote in at the same moment", async () => {
    await connect();
    await teach(ARCHIVE);
    const first = await t.receive(inbox, PARCEL);
    mailbox.deliver({ ...PARCEL, date: at(60_000) });
    mailbox.deliver({ ...PARCEL, from: KNOWN, text: "Can you take it in for me?", automated: false, date: at(120_000) });
    await t.sync(inbox);
    const { thread } = await t.server.thread(t.person, first.id);
    assert.deepEqual([thread.messageCount, thread.done], [3, false]);
  });

  test("a thread the inbox wrote in: an answer to the person's own mail is never put away", async () => {
    await connect();
    await teach(ARCHIVE);
    await t.receive(inbox, PARCEL);
    await more({ from: { email: "me@acme.example" }, to: [SHOP], text: "Please leave it with the neighbours.", outgoing: true, placement: { inInbox: false } });
    assert.equal((await more({ text: "We can't." })).done, false);
  });

  test("a thread the person began, when the answer comes", async () => {
    await connect();
    await teach(ARCHIVE);
    await t.receive(inbox, { ...PARCEL, from: { email: "me@acme.example" }, to: [SHOP], subject: "Where is my parcel?", outgoing: true, placement: { inInbox: false } });
    const answer = await more({ subject: "Where is my parcel?", text: "On its way." });
    assert.deepEqual([answer.messageCount, answer.done], [2, false]);
  });

  test("a thread that came with somebody else's mail in it already", async () => {
    await connect();
    const rule = await teach(ARCHIVE);
    mailbox.deliver({ ...PARCEL, date: at(-2 * HOUR) });
    mailbox.deliver({ ...PARCEL, from: KNOWN, text: "Can you take it in for me?", automated: false, date: at(-HOUR) });
    await t.sync(inbox);
    assert.equal((await t.threadBySubject(PARCEL.subject)).done, false);
    assert.equal(await hits(rule), 0);
  });

  test("a thread whose mail two rules share, or that a rule fits only in part", async () => {
    await connect();
    await teach(ARCHIVE, { from: SHOP.email });
    await teach([{ kind: "stack", stack: "set_aside" }], { from: SHOP.email, subjectContains: "customs" });
    await t.receive(inbox, PARCEL);
    // A thread keeps its first subject, so looking for the second finds none.
    const second = await more({ subject: "Your parcel: customs to pay" }).catch(() => t.threadBySubject(PARCEL.subject));
    assert.deepEqual([second.messageCount, second.done, second.stack], [2, false, undefined]);
  });

  test("when it is off, or was deleted", async () => {
    await connect();
    const rule = await teach(ARCHIVE);
    await t.receive(inbox, PARCEL);
    await t.server.updateRule(t.person, rule.id, { enabled: false });
    assert.equal((await more()).done, false);
    await t.server.updateRule(t.person, rule.id, { enabled: true });
    assert.equal((await more()).done, true);
    await t.server.deleteRule(t.person, rule.id);
    assert.equal((await more()).done, false);
  });

  test("mail a blocked sender wrote into it is passed over: it changes nothing a person sees", async () => {
    await connect();
    const pest = { email: "pest@brightfield.example" };
    const cold = await t.receive(inbox, { from: pest, subject: "Quick call?" });
    await act(cold, { kind: "block_sender" });
    await teach(ARCHIVE);
    await t.receive(inbox, PARCEL);
    await more({ from: pest, text: "Quick call?" });
    assert.equal((await more()).done, true);
  });
});

describe("what a person sorted by hand stays", () => {
  test("their category", async () => {
    await connect();
    await teach([{ kind: "categorize", category: "notification" }]);
    const first = await t.receive(inbox, PARCEL);
    await act(first, { kind: "categorize", category: "receipt" });
    assert.equal((await more()).category, "receipt");
  });

  test("on a stack, or waiting to come back", async () => {
    await connect();
    await teach(ARCHIVE);
    const first = await t.receive(inbox, PARCEL);
    await act(first, { kind: "stack", stack: "set_aside" });
    const pinned = await more();
    assert.deepEqual([pinned.stack, pinned.done], ["set_aside", false]);
    await act(first, { kind: "unstack" });
    await act(first, { kind: "come_back", at: at(DAY) });
    const waiting = await more();
    assert.deepEqual([waiting.comeBackAt, waiting.done], [at(DAY).replace(".000Z", "Z"), false]);
  });

  test("on a stack since they labelled it in the mailbox, or an agent put it off, which no record of theirs says", async () => {
    await connect("gmail");
    await teach(ARCHIVE);
    await t.receive(inbox, PARCEL);
    const [message] = mailbox.messages().filter((m) => m.from.email === SHOP.email);
    mailbox.update(message!.ref, { placement: { stack: "reply_later" } });
    await t.sync(inbox);
    const stacked = await more();
    assert.deepEqual([stacked.stack, stacked.done], ["reply_later", false]);

    const other = await t.receive(inbox, { ...PARCEL, subject: "Another parcel", threadKey: "another" });
    const agent = (await t.agent([inbox.id])).caller;
    await t.server.act(agent, { threadIds: [other.id], action: { kind: "come_back", at: at(DAY) } });
    const waiting = await more({ subject: "Another parcel", threadKey: "another" });
    assert.deepEqual([waiting.comeBackAt, waiting.done], [at(DAY).replace(".000Z", "Z"), false]);
  });

  test("brought back to the inbox, until they archive it themselves", async () => {
    await connect();
    const rule = await teach(ARCHIVE);
    const first = await t.receive(inbox, PARCEL);
    await act(first, { kind: "not_done" });
    assert.equal((await more()).done, false);
    await act(first, { kind: "done" });
    assert.equal((await more()).done, true, "the rule agrees with their own archiving");
    assert.equal(await hits(rule), 1);
  });

  test("the rule's own archiving undone counts as bringing it back; their own slip undone doesn't", async () => {
    await connect();
    await teach(ARCHIVE);
    const first = await t.receive(inbox, PARCEL);
    const byRule = (await t.server.handled(t.person, {})).items.find(({ record }) => record.threadId === first.id)!.record;
    await t.server.undo(t.person, byRule.id);
    assert.equal((await more()).done, false);

    const other = await t.receive(inbox, { ...PARCEL, subject: "Another parcel", threadKey: "another" });
    const [pinned] = (await act(other, { kind: "stack", stack: "set_aside" })).records;
    await t.server.undo(t.person, pinned!.id);
    assert.equal((await more({ subject: "Another parcel", threadKey: "another" })).done, true);
  });

  test("a mail that came back when they asked for it", async () => {
    await connect();
    await teach(ARCHIVE);
    const first = await t.receive(inbox, PARCEL);
    await act(first, { kind: "come_back", at: at(HOUR) });
    await t.tick(2 * HOUR);
    assert.equal((await more()).done, false);
  });

  test("whether it is a task", async () => {
    await connect();
    await teach([{ kind: "task" }]);
    const first = await t.receive(inbox, PARCEL);
    assert.equal(first.task?.source, "rule");
    await act(first, { kind: "not_task" });
    assert.equal((await more()).task, undefined);
  });

  test("whether it is a task, said in the mailbox", async () => {
    await connect("gmail");
    await teach([{ kind: "task" }]);
    await t.receive(inbox, PARCEL);
    const [message] = mailbox.messages().filter((m) => m.from.email === SHOP.email);
    assert.equal(message!.placement.task, true);
    mailbox.update(message!.ref, { placement: { task: false } });
    await t.sync(inbox);
    assert.equal((await more()).task, undefined);
  });
});

describe("a thread that skipped Screening", () => {
  const ORDER: DeliverInput = {
    from: { name: "Fernway", email: "orders@fernway.example" }, subject: "Your order has shipped", text: "Order #112-3456789 is on its way. It costs €42.00.",
    automated: true, fromCheck: { result: "verified", domain: "fernway.example" }, signedRecipients: ["to"], threadKey: "order",
  };

  test("isn't screened again by mail its rule sorts, and nobody is let in", async () => {
    await connect("gmail");
    await t.aiOn();
    t.models.choose = (request) => (request.options.some(({ value }) => value === "none") ? "order" : "receipt");
    const first = await t.receive(inbox, ORDER);
    assert.deepEqual([first.screened, first.skippedScreening], [false, "order"]);
    await teach([{ kind: "read" }], { from: ORDER.from.email });
    const asked = t.models.sent("choose").length;
    const second = await t.receive(inbox, { ...ORDER, automated: false, text: "Hi, a person here: can you call us back?", date: at(HOUR) });
    assert.deepEqual([second.messageCount, second.screened, second.unread], [2, false, false]);
    assert.equal(t.models.sent("choose").length, asked, "the gate has nothing to judge");
    const sale = await t.receive(inbox, { from: { email: "sales@fernway.example" }, subject: "Winter sale", automated: true });
    assert.equal(sale.screened, true);
  });
});
