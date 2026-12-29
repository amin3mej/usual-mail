// What a conversation is about in a few words (`Thread.gist`; docs/contract-ai.md, "Summaries"; the owner's order of
// 2026-12-29): asked with its summary in one request, checked as a summary is, gone where the summary goes, and asked once
// of the conversations a server had before.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { GIST_LIMIT, type Inbox, type Thread } from "@usualmail/core";
import { eq } from "drizzle-orm";
import { EVENT_AGAIN, GIST_AGAIN } from "../src/ai/ask-again.ts";
import { acceptGist } from "../src/ai/prompt.ts";
import { serverState, threads } from "../src/db/index.ts";
import { dataItems, MailServer, type ObjectRequest } from "../src/index.ts";
import { at, historyFromKnown, HOUR, KNOWN, makeServer, type TestServer } from "./helpers.ts";

let t: TestServer;
let inbox: Inbox;
beforeEach(async () => {
  t = await makeServer();
  ({ inbox } = await t.connect({ address: "me@gists.example", history: [historyFromKnown] }));
  t.models.choose = () => "conversation";
});
afterEach(() => t.close());

const answer = (summary: string | null, gist: unknown, task: object = {}) => {
  t.models.extract = () => ({ summary, gist, task: null, action: null, dueDate: null, dueTime: null, dueEndTime: null, ...task });
};
const asked = () => t.models.sent("extract").map((sent) => sent.request as ObjectRequest).filter((request) => request.name === "conversation");
const mail = (subject: string, more: object = {}): Promise<Thread> =>
  t.receive(inbox, { from: KNOWN, subject, text: "Could you sign the contract and confirm the renewal by Friday?", messageId: `${subject}@lumen.example`, ...more });
const now = async (thread: Thread) => (await t.server.thread(t.person, thread.id)).thread;

describe("a conversation's gist", () => {
  test("comes with its summary in one request, and is served beside it", async () => {
    await t.aiOn();
    answer("Dana asks you to confirm the renewal by Friday.", "Confirm the 2027 renewal.");
    const thread = await now(await mail("Contract"));
    assert.deepEqual([thread.summary, thread.gist], ["Dana asks you to confirm the renewal by Friday.", "Confirm the 2027 renewal"]);
    assert.equal(asked().length, 1);
    assert.match(asked()[0]!.instructions, /gist: the same as a title of at most six words/);
  });

  test("new mail brings a new one with the new summary; one that can't be used leaves the subject to stand for it", async () => {
    await t.aiOn();
    answer("First.", "Confirm the renewal");
    const thread = await mail("Contract");
    answer("Second.", "Renewal confirmed");
    await mail("Contract", { messageId: "two@lumen.example", inReplyTo: "Contract@lumen.example", date: at(HOUR) });
    assert.deepEqual([(await now(thread)).summary, (await now(thread)).gist], ["Second.", "Renewal confirmed"]);
    answer("Third.", "<b>Now</b>");
    await mail("Contract", { messageId: "three@lumen.example", inReplyTo: "Contract@lumen.example", date: at(2 * HOUR) });
    assert.deepEqual([(await now(thread)).summary, (await now(thread)).gist], ["Third.", undefined]);
  });

  test("a one-time code has none, and undoing that brings it back; another category doesn't show it", async () => {
    await t.aiOn();
    answer("Dana asks you to confirm.", "Confirm the renewal");
    const thread = await mail("Contract");
    const { records } = await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "categorize", category: "otp" } });
    assert.deepEqual([(await now(thread)).summary, (await now(thread)).gist], [undefined, undefined]);
    await t.server.undo(t.person, records[0]!.id);
    assert.equal((await now(thread)).gist, "Confirm the renewal");
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "categorize", category: "newsletter" } });
    assert.equal((await now(thread)).gist, undefined);
  });

  test("is one short plain line", () => {
    assert.equal(acceptGist(" Confirm the\n2027 renewal. "), "Confirm the 2027 renewal");
    assert.equal(acceptGist("Lunch at one..."), "Lunch at one...");
    assert.ok(acceptGist("Two candidates for the design role ".repeat(4))!.length <= GIST_LIMIT);
    for (const bad of [null, undefined, 7, "", " ", ".", "<b>Hi</b>", "Write to [address]", "a\u202eb"]) assert.equal(acceptGist(bad), null, JSON.stringify(bad));
  });
});

describe("conversations from before there were gists", () => {
  /** A server started on a store that had every asking-again but this one. */
  async function restart(): Promise<void> {
    t.models.requests.length = 0;
    const again = await MailServer.create(t.host, { providers: t.providers, models: t.models });
    await again.start();
    await again.whenIdle();
    await again.stop();
  }
  const row = async (thread: Thread) => (await t.host.db.select().from(threads).where(eq(threads.id, thread.id)).get())!;

  test("are asked once, those still open; only the gist is taken", async () => {
    await t.aiOn();
    answer("Old summary.", null, { task: "request", action: "Sign the contract" });
    const open = await mail("Open");
    const done = await mail("Done");
    await t.server.act(t.person, { threadIds: [done.id], action: { kind: "done" } });
    t.models.choose = () => "newsletter";
    await mail("News");
    const before = await row(open);
    assert.equal(before.task?.action, "Sign the contract");
    await t.host.db.update(serverState).set({ detailsAskedAgain: EVENT_AGAIN });

    answer("New summary.", "Confirm the 2027 renewal");
    await restart();
    assert.deepEqual(asked().map((request) => dataItems(request.data)[0]!.subject), ["Open"]);
    const after = await row(open);
    assert.deepEqual([after.gist, after.summary, after.task, after.paymentAgain, after.summaryDue], ["Confirm the 2027 renewal", "Old summary.", before.task, false, false]);
    assert.equal((await row(done)).gist, null);
    assert.equal((await t.host.db.select().from(serverState).get())!.detailsAskedAgain, GIST_AGAIN);
    assert.ok(t.infos.includes("The AI is asked for the gist of 1 conversations"));
    await restart();
    assert.equal(asked().length, 0, "once");
  });

  test("one that gets new mail before its turn is asked about all of it", async () => {
    await t.aiOn();
    answer("Old summary.", null);
    const thread = await mail("Open");
    await t.host.db.update(threads).set({ summaryDue: true, paymentAgain: true }).where(eq(threads.id, thread.id));
    answer("New summary.", "Renewal confirmed");
    await mail("Open", { messageId: "two@lumen.example", inReplyTo: "Open@lumen.example", date: at(HOUR) });
    assert.deepEqual([(await row(thread)).summary, (await row(thread)).gist], ["New summary.", "Renewal confirmed"]);
  });
});
