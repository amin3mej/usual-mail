// Answers owed (docs/contract-answers.md): who is waiting on whom, end to end with the server's own reading (no AI key):
// when a thread is listed, what takes it off, "No reply needed", and what the lists leave out. The AI's question is in
// answers-ai.test.ts, the wait and the words in answers-due.test.ts and answers-words.test.ts.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { ServiceError, type AnswerOwedBy, type Caller, type Inbox, type Thread } from "@usualmail/core";
import { whoOwes, type OwnAddresses } from "../src/answers/owed.ts";
import type { MemoryMailbox } from "../src/testing/index.ts";
import { at, DAY, historyFromKnown, HOUR, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

const ME = "me@answers.example";
const MINUTE = 60_000;

let t: TestServer;
let inbox: Inbox;
let mailbox: MemoryMailbox;
// START is a Monday, 09:30, and the test host names no time zone: UTC.
beforeEach(async () => {
  t = await makeServer();
  ({ inbox, mailbox } = await t.connect({ address: ME, history: [historyFromKnown] }));
});
afterEach(() => t.close());

async function owed(owedBy: AnswerOwedBy, caller: Caller = t.person, inboxId?: string): Promise<string[]> {
  return (await t.server.answers(caller, { owedBy, ...(inboxId && { inboxId }) })).items.map((thread) => thread.subject);
}

/** The person wrote it in another mail app: it comes in with the next sync, from Sent. */
async function wrote(subject: string, text: string, more: { inReplyTo?: string; to?: string; messageId?: string } = {}): Promise<Thread> {
  mailbox.deliver({
    from: { email: ME }, to: [{ email: more.to ?? KNOWN.email }], outgoing: true, subject, text,
    ...(more.inReplyTo && { inReplyTo: more.inReplyTo }), ...(more.messageId && { messageId: more.messageId }),
  });
  await t.sync(inbox);
  return t.threadBySubject(subject);
}

/** A question from someone the inbox knows. */
const question = (subject = "Contract", more: object = {}) =>
  t.receive(inbox, { from: KNOWN, subject, text: "Could you send me the signed contract?", messageId: `${subject.replaceAll(" ", "-")}@lumen.example`, ...more });

describe("You owe a reply", () => {
  test("someone asked: listed after one working day, with an event and a count, until the person answers", async () => {
    const thread = await question();
    assert.equal(thread.answerOwedBy, undefined, "not at once: it is new");
    await t.tick(DAY - MINUTE);
    assert.deepEqual(await owed("you"), []);
    const events = listen(t);
    await t.tick(MINUTE);
    const [listed] = (await t.server.answers(t.person, { owedBy: "you" })).items;
    assert.deepEqual([listed?.subject, listed?.answerOwedBy, listed?.done], ["Contract", "you", false]);
    assert.ok(listed!.version > thread.version);
    assert.ok(events.events.some((event) => event.type === "thread.changed" && event.thread.id === thread.id && event.thread.answerOwedBy === "you"));
    assert.deepEqual((await t.server.counts(t.person)).all.answers, { you: 1, them: 0 });
    assert.deepEqual((await t.server.home(t.person, {})).items.map((item) => item.answerOwedBy), ["you"], "it stays in Home, saying so");
    events.stop();

    const answered = await wrote("Contract", "Here it is, signed.", { inReplyTo: "Contract@lumen.example" });
    assert.equal(answered.id, thread.id);
    assert.equal(answered.answerOwedBy, undefined);
    assert.deepEqual(await owed("you"), []);
    assert.deepEqual((await t.server.counts(t.person)).all.answers, { you: 0, them: 0 });
  });

  test("over a weekend: asked on Friday, listed on Monday", async () => {
    await t.tick(4 * DAY); // Friday
    await question();
    await t.tick(2 * DAY + 23 * HOUR);
    assert.deepEqual(await owed("you"), []);
    await t.tick(HOUR + MINUTE);
    assert.deepEqual(await owed("you"), ["Contract"]);
  });

  test("mail that asks nothing isn't listed, nor what only quotes a question", async () => {
    await question("Thanks", { text: "Thanks, that is all I needed!" });
    await question("Quoted", { text: "Done!\n\n> Could you send it?" });
    await question("Empty", { text: "" });
    await t.tick(5 * DAY);
    assert.deepEqual(await owed("you"), []);
  });

  test("newer mail starts the wait anew; what it says decides", async () => {
    await question();
    await t.tick(20 * HOUR);
    await question("Contract", { messageId: "c2@lumen.example", inReplyTo: "Contract@lumen.example", text: "And the invoice, please?" });
    await t.tick(20 * HOUR);
    assert.deepEqual(await owed("you"), [], "the first mail is 40 hours old, the newest 20");
    await t.tick(5 * HOUR);
    assert.deepEqual(await owed("you"), ["Contract"]);
    await question("Contract", { messageId: "c3@lumen.example", inReplyTo: "c2@lumen.example", text: "Found it, never mind. Thanks!" });
    assert.deepEqual(await owed("you"), [], "it leaves at once: nobody knows yet whether the new one waits");
    await t.tick(3 * DAY);
    assert.deepEqual(await owed("you"), []);
  });

  test("mail that comes in late, older than the newest, changes nothing", async () => {
    await question();
    await t.tick(DAY);
    const [listed] = (await t.server.answers(t.person, { owedBy: "you" })).items;
    mailbox.deliver({ from: KNOWN, subject: "Contract", text: "An older one.", date: at(-HOUR), inReplyTo: "Contract@lumen.example" });
    await t.sync(inbox);
    const [still] = (await t.server.answers(t.person, { owedBy: "you" })).items;
    assert.deepEqual([still?.id, still?.answerOwedBy], [listed!.id, "you"]);
  });

  test("a mail dated in the days to come (a clock that is off) waits from when it came", async () => {
    await question("Contract", { date: at(3 * DAY) });
    await t.tick(DAY);
    assert.deepEqual(await owed("you"), ["Contract"]);
  });

  test("the newest mail deleted at the provider: the one before it counts, from its own date", async () => {
    await question();
    await t.tick(DAY);
    const thanks = mailbox.deliver({ from: KNOWN, subject: "Contract", text: "Thanks!", inReplyTo: "Contract@lumen.example" });
    await t.sync(inbox);
    assert.deepEqual(await owed("you"), []);
    mailbox.remove(thanks.ref);
    await t.sync(inbox);
    await t.tick(MINUTE);
    assert.deepEqual(await owed("you"), ["Contract"]);
  });

  test("it leaves by itself thirty days after the mail was sent, with an event", async () => {
    const thread = await question();
    await t.tick(DAY);
    assert.deepEqual(await owed("you"), ["Contract"]);
    await t.tick(29 * DAY - MINUTE);
    assert.deepEqual(await owed("you"), ["Contract"]);
    const events = listen(t);
    await t.tick(2 * MINUTE);
    assert.deepEqual(await owed("you"), []);
    assert.ok(events.events.some((event) => event.type === "thread.changed" && event.thread.id === thread.id && event.thread.answerOwedBy === undefined));
    events.stop();
  });

  test("the mailbox's history counts from when it was sent: long unanswered is listed soon after connecting, too old isn't", async () => {
    const { inbox: other } = await t.connect({
      address: "other@answers.example",
      history: [
        { from: { email: "ana@lima.example" }, subject: "Two days ago", text: "Shall we sign?", date: at(-4 * DAY) },
        { from: { email: "ana@lima.example" }, subject: "This morning", text: "Shall we sign?", date: at(-HOUR) },
        { from: { email: "ana@lima.example" }, subject: "Long ago", text: "Shall we sign?", date: at(-31 * DAY) },
        { from: { email: "ana@lima.example" }, subject: "Archived", text: "Shall we sign?", date: at(-4 * DAY), placement: { inInbox: false } },
      ],
    });
    await t.tick(MINUTE);
    assert.deepEqual(await owed("you", t.person, other.id), ["Two days ago"]);
  });
});

describe("They owe you a reply", () => {
  test("the inbox asked: listed after three working days, though its thread is done, until they answer", async () => {
    const thread = await wrote("Quote", "Could you send me a quote by Friday?", { messageId: "q1@answers.example" });
    assert.equal(thread.done, true, "mail the inbox wrote is done from the start");
    await t.tick(3 * DAY - MINUTE);
    assert.deepEqual(await owed("them"), []);
    await t.tick(MINUTE);
    const [listed] = (await t.server.answers(t.person, { owedBy: "them" })).items;
    assert.deepEqual([listed?.subject, listed?.answerOwedBy, listed?.done], ["Quote", "them", true]);
    assert.deepEqual((await t.server.counts(t.person)).all.answers, { you: 0, them: 1 });
    assert.deepEqual(await owed("you"), []);

    await t.receive(inbox, { from: KNOWN, subject: "Quote", text: "Attached. Does that fit your budget?", inReplyTo: "q1@answers.example" });
    assert.deepEqual(await owed("them"), []);
    await t.tick(4 * DAY);
    assert.deepEqual(await owed("you"), ["Quote"], "and then the answer is the person's to give");
  });

  test("what the inbox wrote without asking anything waits for nobody", async () => {
    await wrote("Signed", "Here is the signed contract. Best, Mara");
    await t.tick(5 * DAY);
    assert.deepEqual(await owed("them"), []);
  });

  test("a mail to several people is answered by any of them", async () => {
    await wrote("Date", "Does Tuesday work for everyone?", { messageId: "d1@answers.example" });
    await t.receive(inbox, { from: { email: "else@lumen.example" }, subject: "Date", text: "Works for me.", inReplyTo: "d1@answers.example" });
    await t.tick(5 * DAY);
    assert.deepEqual(await owed("them"), []);
  });
});

describe("Who may owe an answer, by the plain rules", () => {
  const own: OwnAddresses = {
    all: new Set([ME, "hello@answers.example", "me@second.example"]),
    of: (id) => (id === "inb_1" ? new Set([ME, "hello@answers.example"]) : new Set(["me@second.example"])),
  };
  const mail = (more: object) => whoOwes({
    inboxId: "inb_1", outgoing: false, from: KNOWN, to: [{ email: ME }], cc: [], automated: false, listId: null, ...more,
  }, own, new Set(["pest@spam.example"]));
  const sent = (...to: string[]) => mail({ outgoing: true, from: { email: ME }, to: to.map((email) => ({ email })) });

  test("incoming: a person's mail to this inbox, also at its other address, or named nowhere", () => {
    assert.equal(mail({}), "you");
    assert.equal(mail({ to: [{ email: "Hello@Answers.example" }] }), "you");
    assert.equal(mail({ to: [{ email: "team@lumen.example" }] }), "you", "forwarded, or in Bcc");
    assert.equal(mail({ to: [{ email: "team@lumen.example" }, { email: ME }], cc: [{ email: "hello@answers.example" }] }), "you");
  });

  test("not what machines and lists send, nobody's address, one's own other inbox, someone blocked, or a copy", () => {
    assert.equal(mail({ automated: true }), null);
    assert.equal(mail({ listId: "news.lumen.example" }), null);
    for (const email of ["no-reply@shop.example", "noreply@shop.example", "notifications@tool.example", "mailer-daemon@host.example"]) assert.equal(mail({ from: { email } }), null, email);
    assert.equal(mail({ from: { email: "Me@Second.example" } }), null, "the person wrote to themselves");
    assert.equal(mail({ from: { email: "Pest@Spam.example" } }), null);
    assert.equal(mail({ to: [{ email: "team@lumen.example" }], cc: [{ email: ME }] }), null, "only copied in: others were asked");
  });

  test("outgoing: written to somebody else who can answer", () => {
    assert.equal(sent(KNOWN.email), "them");
    assert.equal(sent("me@second.example", KNOWN.email), "them");
    assert.equal(sent("me@second.example"), null, "a note to oneself");
    assert.equal(sent("noreply@shop.example"), null);
    assert.equal(sent("pest@spam.example"), null);
    assert.equal(sent(), null, "only in Cc or Bcc");
    assert.equal(mail({ outgoing: true, from: { email: ME }, to: [{ email: KNOWN.email }], automated: true }), null, "an out-of-office reply");
  });
});

describe("No reply needed", () => {
  test("takes the thread off its list, is recorded and undone, and holds until newer mail", async () => {
    const thread = await question();
    await t.tick(DAY);
    const events = listen(t);
    const { threads, records } = await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "no_answer" } });
    assert.equal(threads[0]!.answerOwedBy, undefined);
    assert.deepEqual([threads[0]!.done, threads[0]!.category], [false, thread.category], "nothing else changes");
    assert.deepEqual(records.map((record) => [record.action.kind, record.state, record.undoable]), [["no_answer", "applied", true]]);
    assert.ok(events.events.some((event) => event.type === "thread.changed" && event.thread.id === thread.id && event.thread.answerOwedBy === undefined));
    events.stop();
    assert.deepEqual(await owed("you"), []);
    await t.tick(3 * DAY);
    assert.deepEqual(await owed("you"), [], "remembered");

    const undone = await t.server.undo(t.person, records[0]!.id);
    assert.equal(undone.threads[0]!.answerOwedBy, "you");
    assert.deepEqual(await owed("you"), ["Contract"]);

    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "no_answer" } });
    await question("Contract", { messageId: "c2@lumen.example", inReplyTo: "Contract@lumen.example", text: "Any news on the contract?" });
    await t.tick(3 * DAY); // It came on a Friday.
    assert.deepEqual(await owed("you"), ["Contract"], "a new mail, a new question");
  });

  test("said again, or of a thread nobody owes an answer on, changes nothing and makes no record", async () => {
    const thread = await question();
    await t.tick(DAY);
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "no_answer" } });
    assert.equal((await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "no_answer" } })).records.length, 0);
    const news = await t.receive(inbox, { from: KNOWN, subject: "News", text: "Is it out yet?", automated: true });
    assert.equal((await t.server.act(t.person, { threadIds: [news.id], action: { kind: "no_answer" } })).records.length, 0);
  });

  test("said before it was time, the thread is never listed for that mail; undone, it is", async () => {
    const thread = await question();
    const { records } = await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "no_answer" } });
    assert.equal(records.length, 1);
    await t.tick(2 * DAY);
    assert.deepEqual(await owed("you"), []);
    await t.server.undo(t.person, records[0]!.id);
    await t.tick(MINUTE);
    assert.deepEqual(await owed("you"), ["Contract"]);
  });

  test("an agent may say it where the person trusts it to act; otherwise it is proposed", async () => {
    await t.server.updateInbox(t.person, inbox.id, { agentAccess: true, trust: "act_with_undo" });
    const thread = await question();
    await t.tick(DAY);
    const { caller } = await t.agent([inbox.id]);
    assert.deepEqual(await owed("you", caller), ["Contract"]);
    const acted = await t.server.act(caller, { threadIds: [thread.id], action: { kind: "no_answer" }, reason: "They wrote that it is settled" });
    assert.equal(acted.records[0]!.state, "applied");
    assert.deepEqual(await owed("you"), []);
    await t.server.undo(t.person, acted.records[0]!.id);

    await t.server.updateInbox(t.person, inbox.id, { trust: "suggest" });
    const proposed = await t.server.act(caller, { threadIds: [thread.id], action: { kind: "no_answer" } });
    assert.equal(proposed.records[0]!.state, "proposed");
    assert.deepEqual(await owed("you"), ["Contract"], "until the person agrees");
    await t.server.approve(t.person, [proposed.records[0]!.id]);
    assert.deepEqual(await owed("you"), []);
  });

  test("no rule can say it", async () => {
    await assert.rejects(
      t.server.createRule(t.person, { inboxId: inbox.id, text: "Dana never waits", match: { from: KNOWN.email }, then: [{ kind: "no_answer" }] }),
      (error: unknown) => error instanceof ServiceError && error.code === "invalid",
    );
  });
});
