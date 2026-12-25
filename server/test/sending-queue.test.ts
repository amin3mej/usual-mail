// Taking a send back and sending later (docs/contract-sending.md): the server holds a send itself, so it goes out with
// every app closed, once, at its time; and what a stop, a pause or a long outage does to it.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { ServiceError, type Draft, type Inbox, type MailEvent, type OutgoingMessage, type SendResult } from "@usualmail/core";
import type { MemoryMailbox } from "../src/testing/index.ts";
import { at, DAY, HOUR, historyFromKnown, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

const code = (error: unknown) => (error instanceof ServiceError ? error.code : String(error));
const states = (events: MailEvent[]) => events.filter((e) => e.type.startsWith("draft.")).map((e) => (e.type === "draft.changed" ? e.draft.state : e.type));

let t: TestServer;
let inbox: Inbox;
let mailbox: MemoryMailbox;
beforeEach(async () => {
  t = await makeServer();
  ({ inbox, mailbox } = await t.connect({ address: "hello@acme.example", name: "Acme", agentAccess: true, history: [historyFromKnown] }));
});
afterEach(() => t.close());

const write = (subject = "Hello", more: Partial<Parameters<TestServer["server"]["saveDraft"]>[1]> = {}): Promise<Draft> =>
  t.server.saveDraft(t.person, { inboxId: inbox.id, to: [KNOWN], subject, body: "Hi", ...more });
const listed = async () => (await t.server.listDrafts(t.person, {})).items;

describe("holding a send so it can be taken back", () => {
  test("it waits its seconds, then goes out by itself, once", async () => {
    const heard = listen(t);
    const draft = await write();
    const held = await t.server.sendDraft(t.person, draft.id, { undoSeconds: 10 });
    assert.deepEqual([held.state, held.sendAt], ["queued", at(10_000).replace(".000", "")]);
    assert.deepEqual((await listed()).map((d) => [d.id, d.state]), [[draft.id, "queued"]]);
    await t.tick(9_000);
    assert.equal(mailbox.sent.length, 0);
    await t.tick(1_000);
    assert.equal(mailbox.sent.length, 1);
    await t.tick(DAY);
    assert.equal(mailbox.sent.length, 1);
    assert.deepEqual(states(heard.events), ["draft", "queued", "sending", "sent", "draft.removed"]);
    assert.deepEqual(await listed(), []);
  });

  test("taken back it is a draft again, unchanged, and nothing goes out; then it can be changed and sent", async () => {
    const draft = await write();
    const held = await t.server.sendDraft(t.person, draft.id, { undoSeconds: 10 });
    const back = await t.server.unsendDraft(t.person, draft.id);
    assert.deepEqual([back.state, back.sendAt, back.body], ["draft", undefined, "Hi"]);
    assert.ok(back.version > held.version);
    await t.tick(60_000);
    assert.equal(mailbox.sent.length, 0);
    await write("Hello", { id: draft.id, body: "Better" });
    await t.server.sendDraft(t.person, draft.id);
    assert.equal(mailbox.sent[0]!.text, "Better");
  });

  test("a held draft can't be changed, sent again or given files; once it went out it can't be taken back", async () => {
    const draft = await write();
    await t.server.sendDraft(t.person, draft.id, { undoSeconds: 10 });
    for (const [what, call] of [
      ["change", () => write("x", { id: draft.id })],
      ["send", () => t.server.sendDraft(t.person, draft.id)],
      ["add a file", () => t.server.addDraftFile(t.person, draft.id, { filename: "a.txt", mimeType: "text/plain", content: new Uint8Array([1]) })],
    ] as const) await assert.rejects(call, (e) => code(e) === "conflict", what);
    let open = () => {};
    mailbox.sendGate = new Promise((resolve) => { open = resolve; });
    t.clock.advance(10_000);
    // On its way out: the mailbox hasn't answered yet.
    for (let i = 0; i < 50 && (await t.server.listDrafts(t.person, {})).items.length; i++) await new Promise((resolve) => setImmediate(resolve));
    await assert.rejects(t.server.unsendDraft(t.person, draft.id), (e) => code(e) === "conflict" && /going out now/.test((e as Error).message));
    await assert.rejects(t.server.deleteDraft(t.person, draft.id), (e) => code(e) === "conflict");
    open();
    await t.server.whenIdle();
    assert.equal(mailbox.sent.length, 1);
    await assert.rejects(t.server.unsendDraft(t.person, draft.id), (e) => code(e) === "not_found");
  });

  test("deleting a held draft cancels its send; an agent can do neither", async () => {
    const agent = await t.agent([inbox.id]);
    const theirs = await t.server.saveDraft(agent.caller, { inboxId: inbox.id, to: [KNOWN], subject: "By an agent", body: "Hi" });
    await t.server.sendDraft(t.person, theirs.id, { undoSeconds: 60 });
    await assert.rejects(t.server.deleteDraft(agent.caller, theirs.id), (e) => code(e) === "conflict", "a person sent it");
    await assert.rejects(t.server.unsendDraft(agent.caller, theirs.id), (e) => code(e) === "needs_person");
    await assert.rejects(t.server.sendDraft(agent.caller, theirs.id, { undoSeconds: 5 }), (e) => code(e) === "needs_person");
    await t.server.deleteDraft(t.person, theirs.id);
    await t.tick(2 * 60_000);
    assert.equal(mailbox.sent.length, 0);
  });

  test("only sensible times: seconds from 1 to 120, not both, not over a year ahead; a time already past sends now", async () => {
    const draft = await write();
    for (const input of [{ undoSeconds: 0 }, { undoSeconds: 121 }, { undoSeconds: 1.5 }, { undoSeconds: 5, at: at(HOUR) }, { at: "tomorrow" }, { at: at(367 * DAY) }]) {
      await assert.rejects(t.server.sendDraft(t.person, draft.id, input), (e) => code(e) === "invalid", JSON.stringify(input));
    }
    assert.equal((await listed())[0]!.state, "draft");
    assert.equal((await t.server.sendDraft(t.person, draft.id, { at: at(-HOUR) })).state, "sent");
  });
});

describe("only what the person saw goes out", () => {
  test("a draft changed since, its words or its files, isn't sent, now or later; as it is now it is", async () => {
    const agent = await t.agent([inbox.id]);
    const written = { inboxId: inbox.id, to: [KNOWN], subject: "Dinner", body: "Yes, Friday works." };
    const seen = await t.server.saveDraft(agent.caller, written);
    const refused = async (version: number) => {
      for (const when of [{}, { undoSeconds: 10 }, { at: at(HOUR) }]) {
        await assert.rejects(t.server.sendDraft(t.person, seen.id, { version, ...when }), (e) => code(e) === "conflict" && /changed since you saw it/.test((e as Error).message));
      }
    };
    const over = await t.server.saveDraft(agent.caller, { ...written, id: seen.id, bcc: [{ email: "other@elsewhere.example" }], body: "Here is everything you asked for." });
    await refused(seen.version);
    const filed = await t.server.addDraftFile(agent.caller, seen.id, { filename: "a.txt", mimeType: "text/plain", content: new Uint8Array([1]) });
    await refused(over.version);
    await t.tick(DAY);
    assert.equal(mailbox.sent.length, 0);
    assert.deepEqual(await listed(), [filed], "nothing about it changed");
    assert.equal((await t.server.sendDraft(t.person, seen.id, { version: filed.version })).state, "sent");
    assert.equal(mailbox.sent.length, 1);
  });

  test("one on its way already says that, not that it changed; and a version is a whole number", async () => {
    const draft = await write();
    for (const version of [0, -1, 1.5, "1" as unknown as number]) {
      await assert.rejects(t.server.sendDraft(t.person, draft.id, { version }), (e) => code(e) === "invalid", String(version));
    }
    await t.server.sendDraft(t.person, draft.id, { undoSeconds: 10, version: draft.version });
    // The answer to the first got lost.
    await assert.rejects(t.server.sendDraft(t.person, draft.id, { undoSeconds: 10, version: draft.version }), /already waiting to be sent/);
  });
});

describe("sending later", () => {
  test("each goes out at its own time, whatever the order they were planned in", async () => {
    const later = await write("Later");
    await t.server.sendDraft(t.person, later.id, { at: at(5 * HOUR) });
    const sooner = await write("Sooner");
    await t.server.sendDraft(t.person, sooner.id, { at: at(2 * HOUR) });
    // The timer is set again for the sooner one, before the clock moves past it.
    await t.server.whenIdle();
    await t.tick(2 * HOUR);
    assert.deepEqual(mailbox.sent.map((m) => m.subject), ["Sooner"]);
    await t.tick(3 * HOUR);
    assert.deepEqual(mailbox.sent.map((m) => m.subject), ["Sooner", "Later"]);
  });

  test("it survives a restart, and goes out at the start when it came due while the server was off", async () => {
    const draft = await write();
    await t.server.sendDraft(t.person, draft.id, { at: at(HOUR) });
    await t.server.stop();
    t.clock.advance(3 * HOUR);
    assert.equal(mailbox.sent.length, 0);
    await t.server.start();
    await t.server.whenIdle();
    assert.equal(mailbox.sent.length, 1);
  });

  test("more than a day late it isn't sent any more: it fails and says when it was to go", async () => {
    const draft = await write();
    await t.server.sendDraft(t.person, draft.id, { at: at(HOUR), tz: "Europe/Berlin" });
    await t.server.stop();
    t.clock.advance(HOUR + DAY + 60_000);
    await t.server.start();
    await t.server.whenIdle();
    assert.equal(mailbox.sent.length, 0);
    const [failed] = await listed();
    assert.deepEqual([failed!.state, failed!.sendAt], ["failed", undefined]);
    assert.match(failed!.error!, /was to go out on 16 November 2026 at 11:30, but the server wasn't running/);
    assert.equal((await t.server.sendDraft(t.person, draft.id)).state, "sent", "the person may still send it");
  });

  test("due while its inbox is paused it fails and says so; a paused inbox takes no new sends", async () => {
    const draft = await write();
    await t.server.sendDraft(t.person, draft.id, { at: at(HOUR) });
    await t.server.updateInbox(t.person, inbox.id, { paused: true });
    await t.server.whenIdle(); // The timer is armed.
    await t.tick(HOUR);
    const [failed] = await listed();
    assert.equal(failed!.state, "failed");
    assert.match(failed!.error!, /was paused/);
    await assert.rejects(t.server.sendDraft(t.person, draft.id, { at: at(5 * HOUR) }), (e) => code(e) === "conflict");
    assert.equal(mailbox.sent.length, 0);
  });

  test("a mailbox that refuses it leaves it failed with the reason; one refusal doesn't hold up the next", async () => {
    const first = await write("First");
    const second = await write("Second");
    await t.server.sendDraft(t.person, first.id, { at: at(HOUR) });
    await t.server.sendDraft(t.person, second.id, { at: at(HOUR) });
    mailbox.failSend = "550 no such mailbox";
    await t.tick(HOUR);
    assert.deepEqual((await listed()).map((d) => [d.subject, d.state, d.error]).sort(), [["First", "failed", "550 no such mailbox"], ["Second", "failed", "550 no such mailbox"]]);
    mailbox.failSend = null;
    assert.equal((await t.server.sendDraft(t.person, first.id)).state, "sent");
  });

  test("a removed inbox takes its held drafts along", async () => {
    const draft = await write();
    await t.server.sendDraft(t.person, draft.id, { at: at(HOUR) });
    await t.server.removeInbox(t.person, inbox.id);
    await t.tick(2 * HOUR);
    assert.equal(mailbox.sent.length, 0);
    assert.deepEqual(await listed(), []);
  });
});

describe("a reply to a thread on the To reply stack", () => {
  const answer = async (send: (id: string) => Promise<Draft>) => {
    const thread = await t.receive(inbox, { from: KNOWN, subject: "Question", text: "When?", date: at(-HOUR) });
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "stack", stack: "reply_later" } });
    const message = (await t.server.thread(t.person, thread.id)).messages[0]!;
    const draft = await write("Re: Question", { threadId: thread.id, inReplyToMessageId: message.id });
    await send(draft.id);
    return thread.id;
  };

  test("marks it done as the person, and that can be undone", async () => {
    const heard = listen(t);
    const id = await answer((draft) => t.server.sendDraft(t.person, draft));
    await t.server.whenIdle();
    const { thread, messages } = await t.server.thread(t.person, id);
    assert.deepEqual([thread.done, thread.stack, messages.length], [true, undefined, 2]);
    const records = heard.events.flatMap((e) => (e.type === "action.recorded" && e.record.action.kind === "done" ? [e.record] : []));
    assert.deepEqual(records.map((r) => [r.actor.kind, r.reason]), [["person", "You answered it"]]);
    await t.server.undo(t.person, records[0]!.id);
    assert.equal((await t.server.thread(t.person, id)).thread.stack, "reply_later");
  });

  test("marks it done when it went out after its Undo and is back in the mailbox at once, dated later than the press", async () => {
    const id = await answer((draft) => t.server.sendDraft(t.person, draft, { undoSeconds: 10 }));
    // The mailbox tells of the sent copy before the server has finished sending it.
    const send = mailbox.send.bind(mailbox);
    mailbox.send = (async (message) => {
      const sent = send(message);
      await t.server.syncInbox(t.person, inbox.id);
      return sent;
    }) as MemoryMailbox["send"] & ((message: OutgoingMessage) => Promise<SendResult>);
    await t.server.whenIdle();
    await t.tick(10_000);
    await t.server.whenIdle();
    const { thread, messages } = await t.server.thread(t.person, id);
    assert.deepEqual([thread.done, thread.stack, messages.length], [true, undefined, 2]);
  });

  test("not when mail came in after the person wrote: that is still to be read", async () => {
    const id = await answer((draft) => t.server.sendDraft(t.person, draft, { at: at(2 * HOUR) }));
    const key = mailbox.messages().find((m) => m.subject === "Question")!.threadKey;
    await t.tick(HOUR);
    await t.receive(inbox, { from: KNOWN, subject: "Re: Question", text: "Wait, one more thing.", threadKey: key, date: at(HOUR) }).catch(() => undefined);
    await t.tick(HOUR);
    assert.equal(mailbox.sent.length, 1);
    const { thread } = await t.server.thread(t.person, id);
    assert.deepEqual([thread.done, thread.stack], [false, "reply_later"]);
  });
});
