// What the two lists of answers owed leave out, and what brings a thread back to them (docs/contract-answers.md, "The
// lists"); their order and pages, whose inboxes they hold, and what a restart, an older version and a forgotten thread
// leave of them.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { eq, inArray } from "drizzle-orm";
import { ServiceError, type ActionInput, type AnswerOwedBy, type Caller, type Inbox, type Thread } from "@usualmail/core";
import { messages, threads } from "../src/db/index.ts";
import { MailServer } from "../src/service/server.ts";
import type { MemoryMailbox } from "../src/testing/index.ts";
import { at, DAY, historyFromKnown, HOUR, KNOWN, makeServer, type TestServer } from "./helpers.ts";

const ME = "me@lists.example";
const MINUTE = 60_000;

let t: TestServer;
let inbox: Inbox;
let mailbox: MemoryMailbox;
beforeEach(async () => {
  t = await makeServer();
  ({ inbox, mailbox } = await t.connect({ address: ME, history: [historyFromKnown] }));
});
afterEach(() => t.close());

async function owed(owedBy: AnswerOwedBy, caller: Caller = t.person, inboxId?: string): Promise<string[]> {
  const subjects = (await t.server.answers(caller, { owedBy, ...(inboxId && { inboxId }) })).items.map((thread) => thread.subject);
  const { all, inboxes } = await t.server.counts(caller);
  assert.equal((inboxId ? inboxes.find((entry) => entry.inboxId === inboxId)! : all).answers[owedBy], subjects.length, "the count is the list's length");
  return subjects;
}

const act = (thread: Thread, action: ActionInput) => t.server.act(t.person, { threadIds: [thread.id], action });

/** They asked a day ago: on "You owe a reply". */
async function youOwe(subject = "Contract"): Promise<Thread> {
  const thread = await t.receive(inbox, { from: KNOWN, subject, text: "Could you send me the signed contract?", messageId: `${subject}@lumen.example` });
  await t.tick(DAY);
  assert.ok((await owed("you")).includes(subject));
  return t.threadBySubject(thread.subject);
}

/** The inbox asked three days ago: on "They owe you a reply". */
async function theyOwe(subject = "Quote", to = KNOWN.email): Promise<Thread> {
  mailbox.deliver({ from: { email: ME }, to: [{ email: to }], outgoing: true, subject, text: "Could you send me a quote?", messageId: `${subject}@lists.example` });
  await t.sync(inbox);
  await t.tick(3 * DAY);
  assert.ok((await owed("them")).includes(subject));
  return t.threadBySubject(subject);
}

describe("You owe a reply: what takes a thread off it, and back", () => {
  test("done, and undone", async () => {
    const thread = await youOwe();
    const { records } = await act(thread, { kind: "done" });
    assert.deepEqual(await owed("you"), []);
    await t.server.undo(t.person, records[0]!.id);
    assert.deepEqual(await owed("you"), ["Contract"]);
    await act(thread, { kind: "done" });
    await act(thread, { kind: "not_done" });
    assert.deepEqual(await owed("you"), ["Contract"]);
  });

  test("a snooze, until it comes back", async () => {
    const thread = await youOwe();
    await act(thread, { kind: "come_back", at: new Date(t.clock.now() + DAY).toISOString() });
    assert.deepEqual(await owed("you"), []);
    await t.tick(DAY + MINUTE);
    assert.deepEqual(await owed("you"), ["Contract"]);
  });

  test("To reply, which interfaces show on the same page; not Set aside", async () => {
    const thread = await youOwe();
    await act(thread, { kind: "stack", stack: "set_aside" });
    assert.deepEqual(await owed("you"), ["Contract"]);
    await act(thread, { kind: "stack", stack: "reply_later" });
    assert.deepEqual(await owed("you"), []);
    await act(thread, { kind: "unstack" });
    assert.deepEqual(await owed("you"), ["Contract"]);
  });

  test("the trash, and out of it", async () => {
    const thread = await youOwe();
    const { records } = await act(thread, { kind: "trash" });
    assert.deepEqual(await owed("you"), []);
    await t.server.undo(t.person, records[0]!.id);
    assert.deepEqual(await owed("you"), ["Contract"]);
  });

  test("another category than people's mail, and back", async () => {
    const thread = await youOwe();
    await act(thread, { kind: "categorize", category: "newsletter" });
    assert.deepEqual(await owed("you"), []);
    await act(thread, { kind: "categorize", category: "conversation" });
    assert.deepEqual(await owed("you"), ["Contract"]);
  });

  test("a stranger's mail waits in Screening and is listed once they are let in, however long ago they wrote", async () => {
    const thread = await t.receive(inbox, { from: { email: "new@stranger.example" }, subject: "Hello", text: "Could we work together?" });
    await t.tick(2 * DAY);
    assert.deepEqual(await owed("you"), []);
    assert.equal((await t.threadBySubject("Hello")).answerOwedBy, undefined);
    await act(thread, { kind: "allow_sender" });
    await t.tick(MINUTE);
    assert.deepEqual(await owed("you"), ["Hello"]);
  });

  test("a thread that was done when its time came is looked at when it is brought back", async () => {
    const thread = await t.receive(inbox, { from: KNOWN, subject: "Later", text: "Could you call me?" });
    await act(thread, { kind: "done" });
    await t.tick(2 * DAY);
    assert.deepEqual(await owed("you"), []);
    await act(thread, { kind: "not_done" });
    await t.tick(MINUTE);
    assert.deepEqual(await owed("you"), ["Later"]);
  });
});

describe("They owe you a reply: what takes a thread off it", () => {
  test("a snooze and To reply do; done and any category don't", async () => {
    const thread = await theyOwe();
    assert.equal(thread.done, true);
    await act(thread, { kind: "categorize", category: "receipt" });
    assert.deepEqual(await owed("them"), ["Quote"]);
    await act(thread, { kind: "stack", stack: "reply_later" });
    assert.deepEqual(await owed("them"), []);
    await act(thread, { kind: "unstack" });
    assert.deepEqual(await owed("them"), ["Quote"]);
    await act(thread, { kind: "come_back", at: new Date(t.clock.now() + DAY).toISOString() });
    assert.deepEqual(await owed("them"), []);
    await act(thread, { kind: "cancel_come_back" });
    assert.deepEqual(await owed("them"), ["Quote"]);
    await act(thread, { kind: "trash" });
    assert.deepEqual(await owed("them"), []);
  });
});

describe("Blocked senders", () => {
  test("nobody is owed an answer they blocked, nor waits for theirs; undoing the block brings both back", async () => {
    const thread = await youOwe();
    await theyOwe();
    assert.deepEqual(await owed("you"), ["Contract"]);
    const { records } = await act(thread, { kind: "block_sender" });
    await t.tick(MINUTE);
    assert.deepEqual([await owed("you"), await owed("them")], [[], []]);
    assert.equal((await t.threadBySubject("Contract")).answerOwedBy, undefined);
    await t.server.undo(t.person, records[0]!.id);
    await t.tick(MINUTE);
    assert.deepEqual([await owed("you"), await owed("them")], [["Contract"], ["Quote"]]);
  });

  test("a mail a blocked sender writes into somebody else's thread changes nothing", async () => {
    await youOwe();
    await t.receive(inbox, { from: { email: "pest@spam.example" }, subject: "Buy", text: "Buy now?" });
    await act(await t.threadBySubject("Buy"), { kind: "block_sender" });
    await t.receive(inbox, { from: { email: "pest@spam.example" }, subject: "Contract", text: "Buy it!", inReplyTo: "Contract@lumen.example" }).catch(() => {});
    await t.tick(MINUTE);
    assert.deepEqual(await owed("you"), ["Contract"]);
  });
});

describe("The lists", () => {
  test("the longest waiting first, in pages, over every inbox the caller may see", async () => {
    const { inbox: other, mailbox: second } = await t.connect({ address: "second@lists.example", history: [historyFromKnown] });
    const ask = async (box: Inbox, from: MemoryMailbox, subject: string) => {
      from.deliver({ from: KNOWN, subject, text: "Could you call me?" });
      await t.sync(box);
      await t.tick(HOUR);
    };
    await ask(inbox, mailbox, "First");
    await ask(other, second, "Second");
    await ask(inbox, mailbox, "Third");
    await t.tick(2 * DAY);
    assert.deepEqual(await owed("you"), ["First", "Second", "Third"]);
    assert.deepEqual(await owed("you", t.person, other.id), ["Second"]);
    const one = await t.server.answers(t.person, { owedBy: "you", limit: 2 });
    assert.deepEqual(one.items.map((thread) => thread.subject), ["First", "Second"]);
    const two = await t.server.answers(t.person, { owedBy: "you", limit: 2, cursor: one.nextCursor! });
    assert.deepEqual([two.items.map((thread) => thread.subject), two.nextCursor], [["Third"], undefined]);

    await t.server.updateInbox(t.person, other.id, { agentAccess: true });
    const { caller } = await t.agent([other.id]);
    assert.deepEqual(await owed("you", caller), ["Second"]);
    await assert.rejects(t.server.answers(caller, { owedBy: "you", inboxId: inbox.id }), ServiceError);
  });

  test("whose side it is must be said, and be one of two", async () => {
    for (const query of [{}, { owedBy: "me" }, { owedBy: "you", since: "x" }]) {
      await assert.rejects(t.server.answers(t.person, query as never), (error: unknown) => error instanceof ServiceError && error.code === "invalid", JSON.stringify(query));
    }
  });

  test("the server says that it knows answers", async () => {
    assert.equal((await t.server.info()).answers, true);
  });

  test("a hundred threads whose time comes at once are all listed", async () => {
    for (let i = 0; i < 120; i++) mailbox.deliver({ from: KNOWN, subject: `Question ${String(i).padStart(3, "0")}`, text: "Could you call me?" });
    await t.sync(inbox);
    await t.tick(DAY);
    // Fifty in one go, the rest at once after them (the test's clock has to move for a timer to fire).
    await t.tick();
    await t.tick();
    assert.equal((await t.server.counts(t.person)).all.answers.you, 120);
  });
});

/** The server stopped and started again on the same store. */
async function restart(between: () => Promise<void> | void = () => {}): Promise<void> {
  await t.server.stop();
  await between();
  t.server = await MailServer.create(t.host, { providers: t.providers, models: t.models });
  await t.server.start();
  await t.server.whenIdle();
}

describe("What is kept", () => {
  test("a restart loses nothing: what was listed is, what was coming comes, what was said stays said", async () => {
    await youOwe("Listed");
    await act(await youOwe("Settled"), { kind: "no_answer" });
    await t.receive(inbox, { from: KNOWN, subject: "Coming", text: "Could you call me?" });
    await restart(() => void t.clock.advance(DAY));
    assert.deepEqual(await owed("you"), ["Listed", "Coming"]);
  });

  test("mail an older version of the server took in between is seen at the next start", async () => {
    const thread = await youOwe();
    // The older version, which knows nothing of answers, took in the newest mail: what is kept is of the one before it.
    await restart(async () => {
      await t.host.db.update(threads).set({ answer: { messageId: "msg_before", owedBy: "you", at: Date.parse(at(-DAY)), asked: true } }).where(eq(threads.id, thread.id));
    });
    const row = await t.host.db.select().from(threads).where(eq(threads.id, thread.id)).get();
    assert.notEqual(row!.answer?.messageId, "msg_before");
    assert.deepEqual(await owed("you"), ["Contract"]);
  });

  test("so is mail in a conversation it began, and in one nobody had been waiting in", async () => {
    const begun = await youOwe("Begun");
    const settled = await youOwe("Settled long ago");
    const thrown = await youOwe("Thrown away");
    await act(thrown, { kind: "trash" });
    // As an older version leaves them: it knows neither what is owed nor what mail may let someone in.
    await restart(async () => {
      const ids = [begun.id, settled.id, thrown.id];
      await t.host.db.update(messages).set({ letsIn: null }).where(inArray(messages.threadId, ids));
      await t.host.db.update(threads).set({ answer: null, answerOwedBy: null, answerLookAt: null }).where(inArray(threads.id, ids));
      await t.host.db.update(threads).set({ answer: { messageId: "msg_before", owedBy: "you", at: Date.parse(at(-DAY)), asked: false } }).where(eq(threads.id, settled.id));
    });
    assert.deepEqual((await owed("you")).sort(), ["Begun", "Settled long ago"]);
  });

  test("a thread whose mail is gone from the mailbox keeps nothing of it", async () => {
    const thread = await youOwe();
    await act(thread, { kind: "no_answer" });
    const [message] = (await t.server.thread(t.person, thread.id)).messages;
    const row = await t.host.db.select().from(threads).where(eq(threads.id, thread.id)).get();
    assert.equal(row!.noAnswerFor, message!.id);
    for (const { ref, subject } of mailbox.messages()) if (subject === "Contract") mailbox.remove(ref);
    await t.sync(inbox);
    const gone = await t.host.db.select().from(threads).where(eq(threads.id, thread.id)).get();
    assert.deepEqual([gone!.removed, gone!.answer, gone!.noAnswerFor, gone!.answerOwedBy, gone!.answerLookAt, gone!.answerAsk], [true, null, null, null, null, false]);
    assert.deepEqual(await owed("you"), []);
  });
});
