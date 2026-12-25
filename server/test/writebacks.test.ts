// Writing back what many actions changed (src/sync/writebacks.ts): together, in parts, and what the mailbox refuses put
// back on the record that asked for it.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { Sqlite3Client } from "@libsql/client/sqlite3";
import type { ActionInput, ActionKind, ActionRecord, Inbox, ProviderOp, Thread } from "@usualmail/core";
import { eq, like } from "drizzle-orm";
import { threads } from "../src/db/index.ts";
import { askedOf } from "../src/service/state.ts";
import type { MemoryMailbox, MemoryMailboxOptions } from "../src/testing/index.ts";
import { NO_STACKS_NOTE } from "../src/testing/memory-provider.ts";
import { at, DAY, historyFromKnown, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

let t: TestServer;
let inbox: Inbox;
let mailbox: MemoryMailbox;
let heard: ReturnType<typeof listen>;

const subjects = (count: number) => Array.from({ length: count }, (_, i) => `Mail ${i + 1}`);

/** An inbox with `count` mails from somebody it knows, the newest first, and nothing left to write. */
async function connect(count: number, more: Partial<MemoryMailboxOptions> = {}): Promise<Thread[]> {
  ({ inbox, mailbox } = await t.connect({
    address: "me@acme.example",
    mailbox: more,
    history: [historyFromKnown, ...subjects(count).map((subject, i) => ({ from: KNOWN, subject, text: "Hello", date: at(-(i + 1) * 60_000) }))],
  }));
  await t.server.whenIdle();
  mailbox.applyCalls.length = 0;
  mailbox.applied.length = 0;
  return (await t.server.senderThreads(t.person, { inboxId: inbox.id, address: KNOWN.email, limit: 200 })).items.filter((thread) => thread.subject.startsWith("Mail"));
}

/** Does it without waiting for the mailbox. */
const act = async (threads: Thread[], action: ActionInput): Promise<ActionRecord[]> =>
  (await t.server.act(t.person, { threadIds: threads.map((thread) => thread.id), action })).records;

/** Holds the mailbox at its next change until the answer is called; the answer's `asked` ends once it has that change. */
function hold(): (() => void) & { asked: Promise<void> } {
  let open!: () => void;
  let ask!: () => void;
  const opened = new Promise<void>((resolve) => (open = resolve));
  const asked = new Promise<void>((resolve) => (ask = resolve));
  const gate = () => {
    ask();
    return opened;
  };
  mailbox.applyGate = gate;
  const release = () => {
    if (mailbox.applyGate === gate) mailbox.applyGate = null;
    open();
  };
  return Object.assign(release, { asked });
}

/** The records as the apps last heard of them. */
const fresh = (records: ActionRecord[]) => records.map(({ id }) =>
  heard.events.flatMap((event) => (event.type === "action.recorded" && event.record.id === id ? [event.record] : [])).at(-1)!);
const states = (records: ActionRecord[]) => fresh(records).map((record) => [record.action.kind, record.state, record.error ?? null]);
/** Their states once the mailbox has answered. */
async function settled(records: ActionRecord[]) {
  await t.server.whenIdle();
  return states(records);
}

const now = async (thread: Thread) => (await t.server.thread(t.person, thread.id)).thread;
const inMailbox = (thread: Thread) => mailbox.messages().find((message) => message.subject === thread.subject)!;
const refOf = (thread: Thread) => inMailbox(thread).ref;
const refuse = (thread: Thread, op: ProviderOp["op"], words = "Message is on hold") => {
  const ref = refOf(thread);
  mailbox.refuse = (asked) => (asked.ref === ref && asked.op === op ? words : undefined);
};

beforeEach(async () => {
  t = await makeServer();
  heard = listen(t);
});
afterEach(async () => t.close());

describe("what waits goes together", () => {
  test("a first change on its own, and everything asked while the mailbox takes it in one call after", async () => {
    const [first, ...rest] = await connect(6);
    const release = hold();
    await act([first!], { kind: "done" });
    for (const thread of rest) await act([thread], { kind: "done" });
    await act(rest.slice(0, 2), { kind: "read" });
    release();
    await t.server.whenIdle();
    assert.deepEqual(mailbox.applyCalls, [1, 7]);
    assert.deepEqual(mailbox.applied.slice(1).map((op) => op.op), ["seen", "seen", "place", "place", "place", "place", "place"], "flags before moves, since a move can rename a message");
    assert.ok(rest.every((thread) => !inMailbox(thread).placement.inInbox));
    // Both changes to one message are known to have gone through: neither is sent again.
    await act(rest.slice(0, 1), { kind: "not_done" });
    await t.server.whenIdle();
    assert.deepEqual(mailbox.applyCalls, [1, 7, 1]);
  });

  test("a message that a move renamed is known by its new name", async () => {
    const [thread] = await connect(1, { renameOnMove: true });
    const refs = [refOf(thread!)];
    for (const kind of ["done", "not_done"] as const) {
      await act([thread!], { kind });
      await t.server.whenIdle();
      refs.push(refOf(thread!));
    }
    assert.equal(new Set(refs).size, 3);
    assert.deepEqual(mailbox.applied.map((op) => op.ref), refs.slice(0, 2));
  });

  test("what is taken back before the mailbox was asked is never sent", async () => {
    const [first, second] = await connect(2);
    const release = hold();
    await act([first!], { kind: "done" });
    const [trashed] = await act([second!], { kind: "trash" });
    await t.server.undo(t.person, trashed!.id);
    release();
    await t.server.whenIdle();
    assert.deepEqual(mailbox.applied.map((op) => [op.op, op.ref]), [["place", refOf(first!)]]);
  });

  test("a thousand changes at a time, each part stored before the next goes", async () => {
    await connect(1_150);
    const release = hold();
    const { batch } = await t.server.actOnSender(t.person, { inboxId: inbox.id, address: KNOWN.email, action: { kind: "read" } });
    release();
    await t.server.whenIdle();
    assert.deepEqual(mailbox.applyCalls, [100, 1_000, 50], "the first hundred alone, then what waited");
    assert.ok(mailbox.messages().every((message) => message.seen));
    // Nothing is left to send.
    await t.server.undoBatch(t.person, batch!);
    await t.server.whenIdle();
    assert.equal(mailbox.applied.length, 2_300);
  });
});

describe("the repair of a whole inbox", () => {
  /** An inbox of 1,150 mails, archived and one thrown away without the mailbox hearing of it, as when a process stops. */
  async function lost(): Promise<void> {
    await connect(1_150);
    const known = await t.threadBySubject("Mail 1150");
    await t.host.db.update(threads).set({ done: true }).where(like(threads.subject, "Mail %"));
    await t.host.db.update(threads).set({ trashed: true }).where(eq(threads.id, known.id));
    // The first good sync after a failed one compares everything.
    mailbox.failSync = "Connection reset";
    await t.sync(inbox);
    mailbox.failSync = null;
  }

  test("sends all that differs, the trash first, and finds nothing the next time", async () => {
    await lost();
    await t.sync(inbox);
    assert.deepEqual(mailbox.applyCalls, [1, 1_000, 149], "gathered over the parts it reads");
    assert.equal(mailbox.applied[0]!.op, "trash");
    const kept = mailbox.messages().filter((message) => message.subject.startsWith("Mail"));
    assert.equal(kept.filter((message) => message.placement.inInbox && !message.placement.trashed).length, 0);
    assert.equal(kept.filter((message) => message.placement.trashed).length, 1);
    mailbox.failSync = "Connection reset";
    await t.sync(inbox);
    mailbox.failSync = null;
    await t.sync(inbox);
    assert.equal(mailbox.applyCalls.length, 3);
  });

  test("never compares more than 500 threads at once", async () => {
    await lost();
    const asked: number[] = [];
    const plain = Sqlite3Client.prototype.execute;
    Sqlite3Client.prototype.execute = async function (this: Sqlite3Client, ...args: Parameters<typeof plain>) {
      const answer = await plain.apply(this, args);
      const statement = args[0] as string | { sql: string };
      const sql = typeof statement === "string" ? statement : statement.sql;
      if (/from "messages" inner join "threads"[^]*inner join "inboxes"/.test(sql)) asked.push(answer.rows.length);
      return answer;
    } as typeof plain;
    try {
      await t.sync(inbox);
    } finally {
      Sqlite3Client.prototype.execute = plain;
    }
    assert.ok(asked.length >= 6, `the inbox twice, in three parts each: ${asked}`);
    assert.ok(Math.max(...asked) <= 500, `${asked}`);
  });

  test("a pause between two calls leaves the rest for when the inbox is resumed", async () => {
    await lost();
    const release = hold();
    const syncing = t.sync(inbox);
    await release.asked;
    const pausing = t.server.updateInbox(t.person, inbox.id, { paused: true });
    release();
    await Promise.all([syncing, pausing]);
    assert.deepEqual(mailbox.applyCalls, [1]);
    await t.server.updateInbox(t.person, inbox.id, { paused: false });
    await t.server.whenIdle();
    assert.equal(mailbox.applyCalls.reduce((sum, count) => sum + count, 0), 1_150);
    assert.ok(mailbox.messages().every((message) => !message.subject.startsWith("Mail") || message.placement.trashed || !message.placement.inInbox));
  });
});

describe("what the mailbox refuses", () => {
  test("is put back on that thread alone, though one call asked for them all", async () => {
    const threads = await connect(4);
    refuse(threads[1]!, "place");
    const records = await act(threads, { kind: "done" });
    await t.server.whenIdle();
    assert.deepEqual(states(records), [["done", "applied", null], ["done", "failed", "Message is on hold"], ["done", "applied", null], ["done", "applied", null]]);
    assert.deepEqual(await Promise.all(threads.map(async (thread) => (await now(thread)).done)), [true, false, true, true]);
    assert.equal(inMailbox(threads[1]!).placement.inInbox, true);
    assert.deepEqual(t.errors, [], "said on its record, not in the log");
  });

  test("fails the record that asked for it, not another on the same mail that went out with it", async () => {
    const [first, second, third] = await connect(3);
    for (const [thread, op, expected] of [
      [second!, "place", [["read", "applied", null], ["done", "failed", "Message is on hold"]]],
      [third!, "seen", [["read", "failed", "Message is on hold"], ["done", "applied", null]]],
    ] as const) {
      refuse(thread, op);
      const release = hold();
      await act([first!], { kind: thread === second ? "done" : "not_done" });
      const records = [...await act([thread], { kind: "read" }), ...await act([thread], { kind: "done" })];
      release();
      await t.server.whenIdle();
      assert.deepEqual(states(records), expected);
      const seen = await now(thread);
      assert.deepEqual([seen.unread, seen.done], [op === "seen", op === "seen"]);
      assert.deepEqual([inMailbox(thread).seen, inMailbox(thread).placement.inInbox], [op === "place", op === "place"], "the mailbox agrees");
    }
    assert.deepEqual(t.errors, []);
  });

  test("each kind of action answers for what it asked: a flag, where the mail is kept, or nothing", () => {
    const asked = (kinds: ActionKind[]) => kinds.map(askedOf);
    assert.deepEqual(asked(["read", "unread"]), ["seen", "seen"]);
    assert.deepEqual(asked(["no_answer"]), [null], "only the server knows of it");
    const places: ActionKind[] = ["categorize", "done", "not_done", "stack", "unstack", "come_back", "cancel_come_back", "allow_sender", "block_sender", "trash", "task", "not_task"];
    assert.deepEqual(asked(places), places.map(() => "place"));
  });

  test("several refused on one mail are put back newest first, so it ends as it was before all of them", async () => {
    const [first, second] = await connect(2);
    refuse(second!, "place");
    const release = hold();
    await act([first!], { kind: "read" });
    const records = [
      ...await act([second!], { kind: "stack", stack: "reply_later" }),
      ...await act([second!], { kind: "done" }),
      ...await act([second!], { kind: "come_back", at: at(DAY), ifNoReply: false }),
    ];
    release();
    await t.server.whenIdle();
    assert.deepEqual(states(records), [["stack", "failed", "Message is on hold"], ["done", "failed", "Message is on hold"], ["come_back", "failed", "Message is on hold"]]);
    const back = await now(second!);
    assert.deepEqual([back.stack, back.done, back.comeBackAt, inMailbox(second!).placement.inInbox], [undefined, false, undefined, true]);
  });

  test("one undone while it still waited was never asked for: what is refused of that mail after it fails alone", async () => {
    const [first, second] = await connect(2);
    refuse(second!, "place");
    const release = hold();
    await act([first!], { kind: "read" });
    const [done] = await act([second!], { kind: "done" });
    await t.server.undo(t.person, done!.id);
    const [stacked] = await act([second!], { kind: "stack", stack: "reply_later" });
    release();
    await t.server.whenIdle();
    assert.deepEqual(states([done!, stacked!]), [["done", "undone", null], ["stack", "failed", "Message is on hold"]]);
    const after = await now(second!);
    assert.deepEqual([after.done, after.stack], [false, undefined]);
  });

  test("an undo and what was asked after it, both refused: the thread is as before both, and the undo can be tried again", async () => {
    const [first, second] = await connect(2);
    const [done] = await act([second!], { kind: "done" });
    await t.server.whenIdle();
    refuse(second!, "place");
    const release = hold();
    await act([first!], { kind: "read" });
    await t.server.undo(t.person, done!.id);
    const [stacked] = await act([second!], { kind: "stack", stack: "reply_later" });
    release();
    await t.server.whenIdle();
    assert.deepEqual(states([done!, stacked!]), [["done", "applied", "Undo failed at the provider: Message is on hold"], ["stack", "failed", "Message is on hold"]]);
    assert.equal(fresh([done!])[0]!.undoable, true);
    const after = await now(second!);
    assert.deepEqual([after.done, after.stack], [true, undefined]);
  });

  test("a refused undo leaves the thread as the action had it, beside an action on another that stands", async () => {
    const [first, second, third] = await connect(3);
    const [record] = await act([second!], { kind: "done" });
    await t.server.whenIdle();
    refuse(second!, "place");
    const release = hold();
    await act([first!], { kind: "read" });
    await t.server.undo(t.person, record!.id);
    const [other] = await act([third!], { kind: "done" });
    release();
    await t.server.whenIdle();
    assert.deepEqual(states([record!, other!]), [["done", "applied", "Undo failed at the provider: Message is on hold"], ["done", "applied", null]]);
    assert.equal((await now(second!)).done, true);
    assert.equal(fresh([record!])[0]!.undoable, true, "to try again");
  });

  test("a refused block lets its sender in again; its undo refused, they are blocked again", async () => {
    const [thread] = await connect(1);
    const blocked = async () => (await t.server.senders(t.person, {})).items.map((sender) => sender.address);
    refuse(thread!, "place");
    const [failed] = await act([thread!], { kind: "block_sender" });
    assert.deepEqual(await blocked(), [KNOWN.email]);
    await t.server.whenIdle();
    assert.deepEqual([states([failed!]), await blocked()], [[["block_sender", "failed", "Message is on hold"]], []]);

    mailbox.refuse = null;
    const [record] = await act([thread!], { kind: "block_sender" });
    await t.server.whenIdle();
    refuse(thread!, "place");
    await t.server.undo(t.person, record!.id);
    assert.deepEqual(await blocked(), []);
    await t.server.whenIdle();
    assert.deepEqual([states([record!]), await blocked()], [[["block_sender", "applied", "Undo failed at the provider: Message is on hold"]], [KNOWN.email]]);
  });

  test("one taken back while the mailbox was asked stays taken back, though it refuses", async () => {
    const [thread] = await connect(1);
    refuse(thread!, "place");
    const release = hold();
    const [record] = await act([thread!], { kind: "done" });
    await release.asked;
    await t.server.undo(t.person, record!.id);
    release();
    await t.server.whenIdle();
    assert.deepEqual([states([record!]), (await now(thread!)).done], [[["done", "undone", null]], false]);
  });

  test("a mailbox that can't be reached refuses all of it, each record saying why", async () => {
    const threads = await connect(3);
    mailbox.failSync = "No connection";
    const records = await act(threads, { kind: "trash" });
    await t.server.whenIdle();
    assert.deepEqual(states(records).map(([, state, error]) => [state, error]), threads.map(() => ["failed", "No connection"]));
    assert.ok((await Promise.all(threads.map(now))).every((thread) => !thread.trashed));
  });

  test("nor is one it gives no answer for, or that fails on the way", async () => {
    const threads = await connect(2);
    mailbox.applyGate = () => Promise.reject(new Error("Connection lost"));
    assert.deepEqual(await settled(await act(threads, { kind: "done" })), threads.map(() => ["done", "failed", "Connection lost"]));
    mailbox.applyGate = null;
    const apply = mailbox.apply.bind(mailbox);
    mailbox.apply = (ops) => apply(ops).slice(0, 1);
    assert.deepEqual(await settled(await act(threads, { kind: "read" })), [["read", "failed", "The provider gave no answer for this change"], ["read", "applied", null]], "the oldest goes first");
  });

  test("what of a refused mail did go through is put back in the mailbox; a refusal of that is only logged", async () => {
    const [thread] = await connect(1);
    const first = inMailbox(thread!);
    const second = mailbox.deliver({ from: KNOWN, subject: "Re: Mail 1", inReplyTo: first.messageId, threadKey: first.threadKey, date: at(0) });
    await t.sync(inbox);
    const inInbox = () => [first, second].map(({ ref }) => mailbox.get(ref)!.placement.inInbox);

    mailbox.refuse = (op) => (op.ref === second.ref ? "Message is on hold" : undefined);
    const records = await act([thread!], { kind: "done" });
    await t.server.whenIdle();
    assert.deepEqual(states(records), [["done", "failed", "Message is on hold"]]);
    assert.deepEqual(inInbox(), [true, true]);
    assert.deepEqual(mailbox.applied.map((op) => op.ref), [first.ref, second.ref, first.ref]);
    assert.deepEqual(t.errors, []);

    let taken = 0;
    mailbox.refuse = (op) => (op.ref === second.ref || taken++ > 0 ? "Message is on hold" : undefined);
    const again = await act([thread!], { kind: "done" });
    await t.server.whenIdle();
    assert.deepEqual(states(again), [["done", "failed", "Message is on hold"]]);
    assert.deepEqual(inInbox(), [false, true]);
    assert.deepEqual(t.errors, [`Couldn't update ${inbox.id} at the provider (threads: 1): Message is on hold`]);

    mailbox.refuse = (op) => (op.ref === first.ref ? "Folder is full" : "Message is on hold");
    assert.deepEqual(await settled(await act([thread!], { kind: "read" })), [["read", "failed", "Folder is full"]], "the first refusal's words");
  });
});

describe("notes on changes that worked", () => {
  test("go on the newest record that moved or labelled the mail, not on a flag set after it", async () => {
    const [first, second] = await connect(2, { keepsStacks: false });
    const release = hold();
    await act([first!], { kind: "read" });
    const records = [...await act([second!], { kind: "stack", stack: "reply_later" }), ...await act([second!], { kind: "read" })];
    release();
    await t.server.whenIdle();
    assert.deepEqual(fresh(records).map((record) => record.note ?? null), [NO_STACKS_NOTE, null]);
  });

  test("on a change that no action asked for are only logged", async () => {
    const [thread] = await connect(1, { kind: "gmail", keepsStacks: false });
    await act([thread!], { kind: "stack", stack: "reply_later" });
    await act([thread!], { kind: "come_back", at: at(DAY) });
    await t.server.whenIdle();
    const notes = () => t.infos.filter((line) => line.startsWith("Note from"));
    assert.deepEqual(notes(), []);
    await t.tick(DAY);
    assert.deepEqual(notes(), [`Note from inbox ${inbox.id}: ${NO_STACKS_NOTE}`]);
  });
});

describe("an inbox that is paused", () => {
  test("holds what waits, and sends all of it together once resumed; a refusal then still fails its record", async () => {
    const threads = await connect(3);
    await t.server.updateInbox(t.person, inbox.id, { paused: true });
    await t.server.whenIdle();
    const records = [...await act([threads[0]!], { kind: "done" }), ...await act([threads[1]!], { kind: "done" }), ...await act([threads[2]!], { kind: "read" })];
    await t.server.whenIdle();
    assert.deepEqual(mailbox.applyCalls, []);
    refuse(threads[1]!, "place");
    await t.server.updateInbox(t.person, inbox.id, { paused: false });
    await t.server.whenIdle();
    assert.equal(mailbox.applyCalls[0], 3, `${mailbox.applyCalls}`);
    assert.deepEqual(states(records), [["done", "applied", null], ["done", "failed", "Message is on hold"], ["read", "applied", null]]);
  });

  test("sends what it held once: what is refused later of the same mail isn't put on it", async () => {
    const [thread, other] = await connect(2);
    await t.server.updateInbox(t.person, inbox.id, { paused: true });
    const [held] = await act([thread!], { kind: "done" });
    await t.server.updateInbox(t.person, inbox.id, { paused: false });
    await t.server.whenIdle();
    refuse(thread!, "place");
    const release = hold();
    await act([other!], { kind: "read" });
    // A sync goes in between, as what is held goes out after one.
    const synced = t.server.syncInbox(t.person, inbox.id);
    const [refused] = await act([thread!], { kind: "stack", stack: "reply_later" });
    release();
    await synced;
    assert.deepEqual(await settled([held!, refused!]), [["done", "applied", null], ["stack", "failed", "Message is on hold"]]);
  });

  test("paused between two parts, the rest waits and goes on once it is resumed", async () => {
    await connect(1_150);
    const first = hold();
    // The first hundred go alone; the rest waits for them and goes in parts.
    await t.server.actOnSender(t.person, { inboxId: inbox.id, address: KNOWN.email, action: { kind: "read" } });
    const second = hold();
    first();
    await second.asked;
    const paused = t.server.updateInbox(t.person, inbox.id, { paused: true });
    await new Promise((resolve) => setTimeout(resolve, 50));
    second();
    await paused;
    await t.server.whenIdle();
    assert.deepEqual(mailbox.applyCalls, [100, 1_000]);
    assert.equal(mailbox.messages().filter((message) => message.seen).length, 1_101, "with the one read before");
    await t.server.updateInbox(t.person, inbox.id, { paused: false });
    await t.server.whenIdle();
    assert.equal(mailbox.applied.length, 1_150, "each once");
    assert.ok(mailbox.messages().every((message) => message.seen));
    assert.deepEqual(t.errors, []);
  });

  test("removed while the mailbox takes a change, nothing is told of what was left", async () => {
    const threads = await connect(3);
    const release = hold();
    await act(threads, { kind: "done" });
    mailbox.refuse = () => "Signed out";
    const removed = t.server.removeInbox(t.person, inbox.id);
    release();
    await removed;
    await t.server.whenIdle();
    assert.deepEqual(t.errors, []);
  });
});
