// The one question the AI is asked about answers owed (docs/contract-answers.md, "Did it ask something"): only when a mail
// has gone unanswered long enough, once, never about a thread that is done, with the fields core names and nothing else;
// and the server's own reading when no usable answer comes.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { AI_ANSWER_FIELD_WORDS, NAMELESS_SENDER, OWN_SENDER, type AnswerOwedBy, type Inbox, type Thread } from "@usualmail/core";
import { SETTLED, WAITS } from "../src/answers/ask.ts";
import { AiServiceError, dataItems, failure, type ChoiceRequest } from "../src/index.ts";
import { at, DAY, historyFromKnown, HOUR, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

const ME = "me@asked.example";
const MINUTE = 60_000;

let t: TestServer;
let inbox: Inbox;
/** What the AI says when asked whether a writer waits. Everything else is a conversation. */
let says: string | null;
beforeEach(async () => {
  t = await makeServer();
  ({ inbox } = await t.connect({ address: ME, history: [historyFromKnown] }));
  await t.aiOn();
  says = WAITS;
  t.models.choose = (request) => (isQuestion(request) ? says : "conversation");
});
afterEach(() => t.close());

const isQuestion = (request: ChoiceRequest): boolean => request.options.some((option) => option.value === WAITS);
/** Every such question that left the server. */
const questions = (): ChoiceRequest[] => t.models.sent("choose").map((sent) => sent.request as ChoiceRequest).filter(isQuestion);
const owed = async (owedBy: AnswerOwedBy): Promise<string[]> => (await t.server.answers(t.person, { owedBy })).items.map((thread) => thread.subject);

const mail = (subject: string, text: string, more: object = {}): Promise<Thread> =>
  t.receive(inbox, { from: KNOWN, subject, text, messageId: `${subject.replaceAll(" ", "-")}@lumen.example`, ...more });

/** The person's own mail, from another app. */
async function wrote(subject: string, text: string, more: object = {}): Promise<Thread> {
  t.mailboxes.get(ME)!.deliver({ from: { email: ME }, to: [{ email: KNOWN.email }], outgoing: true, subject, text, ...more });
  await t.sync(inbox);
  return t.threadBySubject(subject);
}

describe("When the AI is asked", () => {
  test("not when the mail comes, only once it has waited; its yes lists the thread, asked once", async () => {
    await mail("Offer", "Have a look at the offer and tell your colleagues.");
    assert.equal(questions().length, 0);
    await t.tick(DAY - MINUTE);
    assert.equal(questions().length, 0);
    const events = listen(t);
    await t.tick(MINUTE);
    assert.equal(questions().length, 1);
    assert.deepEqual(await owed("you"), ["Offer"], "the AI's yes, where the server's own reading finds no question");
    assert.ok(events.events.some((event) => event.type === "thread.changed" && event.thread.answerOwedBy === "you"));
    events.stop();
    await t.tick(3 * DAY);
    const thread = await t.threadBySubject("Offer");
    const { records } = await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "done" } });
    await t.server.undo(t.person, records[0]!.id);
    await t.tick(DAY);
    assert.deepEqual(await owed("you"), ["Offer"]);
    assert.equal(questions().length, 1, "never twice about the same mail");
  });

  test("its no keeps the thread off the list, though there is a question mark in it", async () => {
    says = SETTLED;
    await mail("Thanks", "Who would have thought? It works now, thank you!");
    await t.tick(DAY);
    assert.equal(questions().length, 1);
    assert.deepEqual(await owed("you"), []);
    await t.tick(2 * HOUR);
    assert.deepEqual([await owed("you"), questions().length], [[], 1]);
  });

  test("the person's own question in a thread that isn't done is asked about too", async () => {
    await mail("Contract", "Here is the draft.");
    await wrote("Contract", "Could you change the date on page two?", { inReplyTo: "Contract@lumen.example" });
    await t.tick(3 * DAY);
    assert.equal(questions().length, 1);
    assert.deepEqual(dataItems(questions()[0]!.data)[0], { subject: "Contract", from: OWN_SENDER, text: "Could you change the date on page two?" });
    assert.deepEqual(await owed("them"), ["Contract"]);
  });

  test("nothing of a thread that is done is sent: the server's own reading decides", async () => {
    await wrote("Quote", "Could you send me a quote?");
    await wrote("Signed", "Here is the signed copy.");
    t.models.requests.length = 0;
    await t.tick(4 * DAY);
    assert.equal(t.models.requests.length, 0);
    assert.deepEqual(await owed("them"), ["Quote"]);
  });

  test("nor of mail the lists would never hold: a newsletter, a stranger's, one to be left alone", async () => {
    t.models.choose = (request) => (isQuestion(request) ? says : request.data.includes("Weekly") ? "newsletter" : "conversation");
    await mail("Weekly", "What did we learn this week?");
    await t.receive(inbox, { from: { email: "new@stranger.example" }, subject: "Hello", text: "Could we work together?" });
    const settled = await mail("Settled", "Could you call me?");
    await t.server.act(t.person, { threadIds: [settled.id], action: { kind: "no_answer" } });
    await t.tick(DAY);
    assert.equal(questions().length, 0);
    assert.deepEqual(await owed("you"), []);
  });

  test("of the first sync's mail, only what may still wait: sorted first, then asked", async () => {
    t.models.choose = (request) => (isQuestion(request) ? says : request.data.includes("Weekly") ? "newsletter" : "conversation");
    await t.connect({
      address: "old@asked.example",
      history: [
        { from: KNOWN, subject: "Weekly", text: "What did we learn?", date: at(-3 * DAY) },
        { from: KNOWN, subject: "Meeting", text: "Does Tuesday work?", date: at(-3 * DAY) },
        { from: KNOWN, subject: "Today", text: "Does Tuesday work?", date: at(-HOUR) },
        { from: KNOWN, subject: "Long ago", text: "Does Tuesday work?", date: at(-31 * DAY) },
      ],
    });
    await t.tick(MINUTE);
    await t.tick(MINUTE);
    assert.deepEqual(questions().map((request) => dataItems(request.data)[0]!.subject), ["Meeting"]);
    assert.deepEqual(await owed("you"), ["Meeting"]);
  });

  test("a mail about to be thirty days old still leaves when it is", async () => {
    await t.connect({
      address: "old@asked.example",
      history: [{ from: KNOWN, subject: "Old", text: "Does Tuesday work?", date: at(-30 * DAY + 20 * MINUTE) }],
    });
    await t.tick(MINUTE);
    assert.deepEqual([await owed("you"), questions().length], [["Old"], 1]);
    await t.tick(20 * MINUTE);
    assert.deepEqual(await owed("you"), []);
  });
});

describe("What the question carries", () => {
  test("the subject, whether the person wrote it, and the mail's own words: no address, no quoted mail, no signature", async () => {
    await mail("Contract", "Could you sign it? Write to ana@lima.example or call.\n\nOn Mon, 16 Nov 2026, Mara <me@asked.example> wrote:\n> Our secret price is 12,000.\n");
    await t.tick(DAY);
    const [request] = questions();
    const [item, ...rest] = dataItems(request!.data);
    assert.equal(rest.length, 0);
    assert.deepEqual(Object.keys(item!), Object.keys(AI_ANSWER_FIELD_WORDS));
    assert.equal(item!.subject, "Contract");
    assert.equal(item!.from, NAMELESS_SENDER, "no name and no address");
    assert.match(String(item!.text), /^Could you sign it\?/);
    const all = JSON.stringify(request);
    for (const never of ["@", KNOWN.name, "secret price", "wrote:"]) assert.ok(!all.includes(never), never);
    assert.deepEqual(request!.options.map((option) => option.value), [WAITS, SETTLED]);
  });

  test("it goes to the categorize job's model and counts as that job's request", async () => {
    await t.server.updateAiSettings(t.person, { models: { categorize: "vendor/own-choice" } });
    await t.server.whenIdle();
    const counted = async (job: string) => (await t.server.aiUsage(t.person, {})).periods.last7Days
      .filter((row) => row.job === job).reduce((sum, row) => sum + row.requests, 0);
    await mail("Contract", "Could you sign it?");
    const sorted = [await counted("categorize"), await counted("summarize")];
    await t.tick(DAY);
    assert.equal(questions()[0]!.model, "vendor/own-choice");
    assert.deepEqual([await counted("categorize"), await counted("summarize")], [sorted[0]! + 1, sorted[1]!]);
  });
});

describe("When no usable answer comes", () => {
  test("an answer that is neither: the server's own reading decides at once", async () => {
    says = "perhaps";
    await mail("Contract", "Could you sign it?");
    await mail("Thanks", "That was all, thank you!");
    await t.tick(DAY);
    assert.deepEqual(await owed("you"), ["Contract"]);
    assert.equal(questions().length, 2);
  });

  test("the service fails: after an hour the server's own reading decides, and nothing more is asked", async () => {
    await mail("Contract", "Could you sign it?");
    await mail("Thanks", "That was all, thank you!");
    t.models.failAll = failure("out_of_credit", "No credit left.");
    await t.tick(DAY);
    assert.deepEqual(await owed("you"), []);
    assert.equal((await t.server.aiStatus(t.person)).pending, 2, "they wait for the AI");
    await t.tick(HOUR);
    assert.deepEqual(await owed("you"), ["Contract"]);
    assert.equal((await t.server.aiStatus(t.person)).pending, 0);
    const asked = questions().length;
    t.models.failAll = null;
    await t.tick(DAY);
    assert.equal(questions().length, asked);
    assert.deepEqual(await owed("you"), ["Contract"]);
  });

  test("nothing needed, said while the AI can't answer: it is never asked about that mail", async () => {
    const thread = await mail("Contract", "Could you sign it?");
    await mail("Other", "Could you call me?");
    t.models.failAll = failure("unavailable", "Not now.");
    await t.tick(DAY);
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "no_answer" } });
    t.models.failAll = null;
    t.models.requests.length = 0;
    for (let i = 0; i < 20; i++) await t.tick(MINUTE);
    assert.deepEqual(questions().map((request) => dataItems(request.data)[0]!.subject), ["Other"]);
    assert.deepEqual(await owed("you"), ["Other"]);
  });

  test("a rate limit is waited out: asked again within the hour, and the AI's answer counts", async () => {
    says = SETTLED;
    await mail("Thanks", "Who would have thought? Thank you!");
    t.models.failures.push(new AiServiceError("unavailable", "Slow down.", { rateLimited: true }));
    await t.tick(DAY);
    assert.deepEqual(await owed("you"), []);
    for (let i = 0; i < 10; i++) await t.tick(MINUTE);
    assert.equal(questions().length, 2);
    await t.tick(2 * HOUR);
    assert.deepEqual(await owed("you"), []);
  });

  test("the AI is paused, or its key is gone: the server's own reading decides at once", async () => {
    await mail("Contract", "Could you sign it?");
    await t.server.updateAiSettings(t.person, { paused: true });
    await t.tick(DAY);
    assert.deepEqual([await owed("you"), questions().length], [["Contract"], 0]);
    await t.server.updateAiSettings(t.person, { paused: false });
    await mail("Second", "Could you call me?");
    await t.server.updateAiSettings(t.person, { credentials: null });
    await t.tick(DAY);
    assert.deepEqual([await owed("you"), questions().length], [["Contract", "Second"], 0]);
  });

  test("paused after the question was planned: it isn't sent, and an hour later the own reading decides", async () => {
    await mail("Contract", "Could you sign it?");
    const release = t.models.pause();
    t.clock.advance(DAY);
    await new Promise((resolve) => setTimeout(resolve, 20));
    await t.server.updateAiSettings(t.person, { paused: true });
    release();
    await t.server.whenIdle();
    await t.tick(HOUR);
    assert.deepEqual(await owed("you"), ["Contract"]);
  });
});

describe("While the question is out", () => {
  /** The clock reaches the mail's time and its question is at the AI, unanswered, until the returned function is called. */
  async function outThen(change: () => Promise<unknown>): Promise<void> {
    const release = t.models.pause();
    t.clock.advance(DAY);
    for (let i = 0; i < 100 && questions().length === 0; i++) await new Promise((resolve) => setTimeout(resolve, 5));
    assert.equal(questions().length, 1);
    await change();
    release();
    await t.server.whenIdle();
  }

  test("newer mail joins the thread: the answer was for the one before it and is dropped", async () => {
    await mail("Contract", "Could you sign it?");
    await outThen(async () => {
      t.mailboxes.get(ME)!.deliver({ from: KNOWN, subject: "Contract", text: "Found it, all good.", inReplyTo: "Contract@lumen.example" });
      await t.server.syncInbox(t.person, inbox.id);
    });
    assert.deepEqual(await owed("you"), []);
    says = SETTLED;
    await t.tick(DAY);
    assert.equal(questions().length, 2, "the newer mail is asked about in its own time");
    assert.deepEqual(await owed("you"), []);
  });

  test("the person says nothing is needed, or answers: it isn't listed", async () => {
    const thread = await mail("Contract", "Could you sign it?");
    await outThen(() => t.server.act(t.person, { threadIds: [thread.id], action: { kind: "no_answer" } }));
    assert.deepEqual(await owed("you"), []);
    await t.tick(DAY);
    assert.deepEqual(await owed("you"), []);
  });

  test("the thread is done meanwhile: brought back, it is listed, and nothing is asked again", async () => {
    const thread = await mail("Contract", "Could you sign it?");
    await outThen(() => t.server.act(t.person, { threadIds: [thread.id], action: { kind: "done" } }));
    assert.deepEqual(await owed("you"), []);
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "not_done" } });
    await t.tick(MINUTE);
    assert.deepEqual(await owed("you"), ["Contract"]);
    assert.equal(questions().length, 1);
  });
});
