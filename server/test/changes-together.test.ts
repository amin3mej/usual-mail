// What saving many threads in one go keeps of saving each alone (src/service/store.ts, `saveThreadStates`): a thread's own
// change and what follows from it, whatever the others are, and nothing for one that stays as it is.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import type { ActionInput, Inbox, MailEvent, Thread } from "@usualmail/core";
import type { MemoryMailbox } from "../src/testing/index.ts";
import { at, DAY, HOUR, historyFromKnown, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

const MINUTE = 60_000;
const PITCH = { name: "Growthpipe", email: "sales@growthpipe.example" };

let t: TestServer;
let inbox: Inbox;
let mailbox: MemoryMailbox;
beforeEach(async () => {
  t = await makeServer();
  ({ inbox, mailbox } = await t.connect({ address: "me@acme.example", agentAccess: true, history: [historyFromKnown] }));
});
afterEach(() => t.close());

const act = (threads: Thread[], action: ActionInput) => t.server.act(t.person, { threadIds: threads.map((thread) => thread.id), action });
const now = async (thread: Thread) => (await t.server.thread(t.person, thread.id)).thread;
const told = (events: MailEvent[]) => events.flatMap((event) => (event.type === "thread.changed" ? [event.thread] : []));

test("a decision that says the same again changes nothing, and tells nobody", async () => {
  const thread = await t.receive(inbox, { from: KNOWN, subject: "Weekly" });
  const { caller } = await t.agent([inbox.id]);
  const decide = () => t.server.decide(caller, [{ threadId: thread.id, category: "newsletter", reason: "It comes every week" }]);
  await decide();
  const { version } = await now(thread);
  const heard = listen(t);
  await decide();
  heard.stop();
  assert.equal((await now(thread)).version, version);
  assert.deepEqual(told(heard.events), []);
});

test("marked unread, each thread's newest message a person sees is, in its own inbox's words on who is blocked", async () => {
  const other = await t.connect({ address: "shop@acme.example", history: [historyFromKnown] });
  const boxes = [[inbox, mailbox], [other.inbox, other.mailbox]] as const;
  await t.server.blockSender(t.person, { inboxId: inbox.id, address: PITCH.email });
  const chats: Thread[] = [];
  for (const [where, box] of boxes) {
    const chat = await t.receive(where, { from: KNOWN, subject: `Lunch ${where.name}`, messageId: `lunch@${where.name}`, date: at(-4 * HOUR) });
    const reply = { subject: `Re: ${chat.subject}`, inReplyTo: `lunch@${where.name}` };
    box.deliver({ ...reply, from: { email: where.name }, to: [KNOWN], outgoing: true, date: at(-2 * HOUR) });
    box.deliver({ ...reply, from: PITCH, text: "Buy now", date: at(-HOUR) });
    await t.sync(where);
    chats.push(chat);
  }
  await act(chats, { kind: "read" });
  await t.server.whenIdle();
  await act(chats, { kind: "unread" });
  await t.server.whenIdle();
  const unseen = boxes.map(([, box]) => box.messages().filter((message) => !message.seen && message.subject.includes("Lunch")).map((message) => message.from.email));
  // Nobody sees what a blocked sender wrote into it, so nobody read it either.
  assert.deepEqual(unseen.map((list) => list.sort()), [[KNOWN.email, PITCH.email].sort(), [PITCH.email]]);
  assert.deepEqual((await Promise.all(chats.map(now))).map((chat) => chat.unread), [true, true]);
});

test("a mail to a stranger lets in each of their threads: each is told, and none is as it was when it was sorted", async () => {
  const strangers: Thread[] = [];
  for (const n of [1, 2]) strangers.push(await t.receive(inbox, { from: PITCH, subject: `Quick question ${n}`, date: at(-n * HOUR) }));
  assert.ok(strangers.every((thread) => thread.screened));
  const { records } = await act(strangers.slice(0, 1), { kind: "categorize", category: "newsletter" });
  assert.equal(records[0]!.undoable, true);
  const draft = await t.server.saveDraft(t.person, { inboxId: inbox.id, to: [{ email: PITCH.email }], subject: "Tell me more", body: "Hello" });
  const heard = listen(t);
  await t.server.sendDraft(t.person, draft.id);
  await t.tick(MINUTE);
  heard.stop();
  assert.deepEqual(told(heard.events).filter((thread) => !thread.screened && strangers.some(({ id }) => id === thread.id)).map((thread) => thread.id).sort(), strangers.map((thread) => thread.id).sort());
  const after = heard.events.flatMap((event) => (event.type === "action.recorded" && event.record.id === records[0]!.id ? [event.record.undoable] : []));
  assert.deepEqual(after, [false]);
});

describe("with the AI on", () => {
  const sorted = (request: unknown, words: string) => JSON.stringify(request).includes(words);
  beforeEach(async () => {
    await t.aiOn();
  });

  test("one of several that is no receipt any more is summarized at once, whatever the others need", async () => {
    t.models.choose = (request) => (sorted(request, "Receipt 12") ? "receipt" : "conversation");
    const receipt = await t.receive(inbox, { from: KNOWN, subject: "Receipt 12", text: "Receipt 12: 49.00 EUR, paid." });
    const chat = await t.receive(inbox, { from: KNOWN, subject: "Lunch", text: "Shall we?" });
    assert.deepEqual([(await now(receipt)).category, (await now(chat)).category], ["receipt", "conversation"]);
    t.models.requests.length = 0;
    await act([receipt, chat], { kind: "categorize", category: "newsletter" });
    await t.server.whenIdle();
    assert.deepEqual(t.models.requests.map(({ request }) => sorted(request, "Receipt 12")), [true]);
  });

  test("one of several brought back, whose time to be answered passed meanwhile, is looked at again", async () => {
    t.models.choose = () => "conversation";
    const asks = await t.receive(inbox, { from: KNOWN, subject: "Contract", text: "Could you sign it?" });
    await act([asks], { kind: "done" });
    await t.tick(DAY);
    const fresh = await t.receive(inbox, { from: KNOWN, subject: "Lunch", text: "Shall we?" });
    await act([fresh], { kind: "done" });
    await act([asks, fresh], { kind: "not_done" });
    // By a timer set for it: nothing else is due so soon.
    await t.tick(1);
    assert.deepEqual((await t.server.answers(t.person, { owedBy: "you" })).items.map((thread) => thread.subject), ["Contract"]);
  });
});
