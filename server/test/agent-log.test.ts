// What an agent read and did, for a person to look up (docs/contract-agents.md, "What it read and did";
// src/service/agent-log.ts): every kind of entry with its words and how many mails it was, the same thing done again as
// one entry, pages, what is dropped and when, and that nothing is handed to an agent that isn't written down.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { AGENT_LOG_DAYS, AGENT_LOG_WORDS_MAX, ServiceError, type AgentLogEntry, type Caller, type Inbox, type Thread } from "@usualmail/core";
import { eq } from "drizzle-orm";
import { agentLog } from "../src/db/index.ts";
import { insertChunks } from "../src/db/params.ts";
import { KEPT_OF_EACH, searchWords } from "../src/service/agent-log.ts";
import { DAY, historyFromKnown, HOUR, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

const MINUTE = 60_000;
let t: TestServer;
let box: Inbox;
let agent: Caller;
let id: string;
beforeEach(async () => {
  t = await makeServer();
  box = (await t.connect({ address: "me@log.example", history: [historyFromKnown], agentAccess: true })).inbox;
  agent = (await t.agent([box.id])).caller;
  id = (agent.actor as { agentId: string }).agentId;
});
afterEach(() => t.close());

const log = async (which = id): Promise<AgentLogEntry[]> => (await t.server.agentLog(t.person, which, {})).items;
/** Entries without their ids and times, the oldest first. */
const said = async (): Promise<Array<Omit<AgentLogEntry, "id" | "at">>> => (await log()).reverse().map(({ id: _id, at: _at, ...rest }) => rest);
let mails = 0;
const newMail = (rest: object = {}): Promise<Thread> => t.receive(box, { from: KNOWN, subject: `Mail ${++mails}`, text: "Hello", ...rest });
const detail = async (thread: Thread) => (await t.server.thread(t.person, thread.id)).messages[0]!;

describe("what is written down", () => {
  test("lists, with which and how many mails; the inbox when it named one", async () => {
    await newMail();
    await newMail();
    await t.server.home(agent, {});
    await t.server.home(agent, { inboxId: box.id });
    await t.server.category(agent, "receipt", {});
    await t.server.category(agent, ["receipt", "invoice"], {});
    await t.server.stack(agent, "reply_later", {});
    await t.server.waiting(agent, {});
    await t.server.screening(agent, {});
    await t.server.tasks(agent, {});
    await t.server.answers(agent, { owedBy: "you" });
    await t.server.handled(agent, {});
    await t.server.listDrafts(agent, {});
    await t.server.triageQueue(agent, {});
    const inbox = { inboxId: box.id };
    assert.deepEqual(await said(), [
      { kind: "listed", words: "home", count: 2 },
      { kind: "listed", words: "home", ...inbox, count: 2 },
      { kind: "listed", words: "category:receipt", count: 0 },
      { kind: "listed", words: "category:receipt,invoice", count: 0 },
      ...["stack:reply_later", "waiting", "screening", "tasks", "answers", "handled", "drafts"].map((words) => ({ kind: "listed" as const, words, count: 0 })),
      { kind: "listed", words: "triage", count: 2 },
    ]);
  });

  test("searches in words a person can type again, a thread it opened, a file it fetched, and that it listens", async () => {
    const thread = await newMail({ subject: "Fragments", text: "See the plan", attachments: [{ id: "a", filename: "plan.txt", mimeType: "text/plain", size: 2, inline: false, data: new TextEncoder().encode("hi") }] });
    const message = await detail(thread);
    await t.server.search(agent, { q: "plan", from: "dana", inboxIds: [box.id] });
    await t.server.thread(agent, thread.id);
    await t.server.fetchAttachment(agent, message.id, message.attachments[0]!.id);
    const heard = listen(t, agent);
    await t.server.whenIdle();
    heard.stop();
    const about = { inboxId: box.id, threadId: thread.id, subject: "Fragments" };
    assert.deepEqual(await said(), [
      { kind: "searched", words: "plan from:dana", inboxId: box.id, count: 1 },
      { kind: "opened", ...about, count: 1 },
      { kind: "file", ...about, words: "plan.txt", count: 1 },
      { kind: "followed", count: 1 },
    ]);
  });

  test("what it did: drafts, actions, undoing, decisions, rules, the guide and briefs", async () => {
    const one = await newMail({ subject: "One" });
    const two = await newMail({ subject: "Two" });
    const inbox = { inboxId: box.id };
    const about = { ...inbox, threadId: one.id, subject: "One" };
    const draft = await t.server.saveDraft(agent, { ...inbox, threadId: one.id, to: [KNOWN], subject: "Re: One", body: "Yes" });
    const withFile = await t.server.addDraftFile(agent, draft.id, { filename: "a.txt", mimeType: "text/plain", content: new TextEncoder().encode("hi") });
    await t.server.draftFile(agent, draft.id, withFile.files![0]!.id);
    await t.server.removeDraftFile(agent, draft.id, withFile.files![0]!.id);
    await t.server.deleteDraft(agent, draft.id);
    const single = await t.server.act(agent, { threadIds: [one.id], action: { kind: "done" } });
    await t.server.undo(agent, single.records[0]!.id);
    const both = await t.server.act(agent, { threadIds: [one.id, two.id], action: { kind: "read" } });
    await t.server.undoBatch(agent, both.records[0]!.batch!);
    await t.server.decide(agent, [{ threadId: one.id, category: "conversation", reason: "A person" }, { threadId: two.id, category: "newsletter", reason: "News" }]);
    const rule = await t.server.createRule(agent, { ...inbox, text: "Dana is read", match: { from: KNOWN.email }, then: [{ kind: "read" }] });
    await t.server.updateRule(agent, rule.id, { text: "Dana's mail is read" });
    await t.server.deleteRule(agent, rule.id);
    await t.server.updateInbox(agent, box.id, { guide: "Dana first." });
    const written = await t.server.writeBrief(agent, { from: new Date(t.clock.now() - HOUR).toISOString(), to: new Date(t.clock.now()).toISOString(), sections: [{ ...inbox, highlights: [one, two].map((thread) => ({ threadId: thread.id, line: "Dana wrote" })) }] });
    await t.server.latestBrief(agent);
    await t.tick(HOUR);
    await t.server.brief(agent, written.id);
    assert.deepEqual(await said(), [
      // Written, a file added and taken off again: three times in one entry.
      { kind: "drafted", ...about, words: "Re: One", count: 3 },
      { kind: "file", ...about, words: "a.txt", count: 1 },
      { kind: "undrafted", ...about, words: "Re: One", count: 1 },
      { kind: "acted", ...about, words: "done", count: 1 },
      { kind: "undid", ...about, words: "done", count: 1 },
      { kind: "acted", ...inbox, words: "read", count: 2 },
      { kind: "undid", ...inbox, count: 2 },
      { kind: "acted", ...inbox, words: "decide", count: 2 },
      { kind: "rule", ...inbox, words: "Dana is read", count: 1 },
      { kind: "rule", ...inbox, words: "Dana's mail is read", count: 2 },
      { kind: "guide", ...inbox, count: 1 },
      { kind: "brief", ...inbox, count: 1 },
      { kind: "listed", words: "brief", count: 2 },
      { kind: "listed", words: "brief", count: 2 },
    ]);
  });

  test("an action across two inboxes is one entry for each, taking it back one for both, and once nothing is left none", async () => {
    const { inbox: second } = await t.connect({ address: "also@log.example", history: [historyFromKnown], agentAccess: true });
    await t.server.updateDevice(t.person, id, { levels: { [box.id]: "act", [second.id]: "act" } });
    const now = { ...agent, inboxIds: [box.id, second.id], levels: { [box.id]: "act", [second.id]: "act" } } as const satisfies Caller;
    const here = [await newMail(), await newMail()];
    const there = await t.receive(second, { from: KNOWN, subject: "There", text: "Hello" });
    const { records } = await t.server.act(now, { threadIds: [...here, there].map((thread) => thread.id), action: { kind: "done" } });
    assert.deepEqual((await said()).sort((a, b) => b.count - a.count), [
      { kind: "acted", words: "done", inboxId: box.id, count: 2 },
      { kind: "acted", words: "done", inboxId: second.id, threadId: there.id, subject: "There", count: 1 },
    ]);
    await t.server.undoBatch(now, records[0]!.batch!);
    await t.tick(HOUR);
    assert.equal((await t.server.undoBatch(now, records[0]!.batch!)).undone, 0);
    assert.deepEqual((await said()).slice(2), [{ kind: "undid", count: 3 }]);
  });

  test("what waits for a person's yes is an entry of its own, and an action names its category or its stack", async () => {
    const [one, two, three] = [await newMail({ subject: "One" }), await newMail({ subject: "Two" }), await newMail({ subject: "Three" })];
    const inbox = { inboxId: box.id };
    await t.server.act(agent, { threadIds: [one!.id, two!.id], action: { kind: "categorize", category: "invoice" } });
    const put = await t.server.act(agent, { threadIds: [one!.id], action: { kind: "stack", stack: "reply_later" } });
    await t.server.undo(agent, put.records[0]!.id);
    // Throwing mail away waits for a person whatever the trust.
    await t.server.act(agent, { threadIds: [two!.id], action: { kind: "trash" } });
    await t.server.updateInbox(t.person, box.id, { trust: "suggest" });
    await t.server.act(agent, { threadIds: [one!.id, two!.id, three!.id], action: { kind: "read" } });
    // Nothing is proposed for the one that is an invoice already.
    await t.server.decide(agent, [{ threadId: one!.id, category: "invoice", reason: "A bill" }, { threadId: three!.id, category: "newsletter", reason: "News" }]);
    assert.deepEqual(await said(), [
      { kind: "acted", ...inbox, words: "categorize:invoice", count: 2 },
      { kind: "acted", ...inbox, threadId: one!.id, subject: "One", words: "stack:reply_later", count: 1 },
      { kind: "undid", ...inbox, threadId: one!.id, subject: "One", words: "stack:reply_later", count: 1 },
      { kind: "proposed", ...inbox, threadId: two!.id, subject: "Two", words: "trash", count: 1 },
      { kind: "proposed", ...inbox, words: "read", count: 3 },
      { kind: "acted", ...inbox, threadId: one!.id, subject: "One", words: "decide", count: 1 },
      { kind: "proposed", ...inbox, threadId: three!.id, subject: "Three", words: "decide", count: 1 },
    ]);
  });

  test("nothing for a person, nothing for what was refused, and nothing for what isn't about mail", async () => {
    const thread = await newMail();
    await t.server.home(t.person, {});
    await t.server.thread(t.person, thread.id);
    await assert.rejects(t.server.thread(agent, "thr_none"));
    await assert.rejects(t.server.act(agent, { threadIds: ["thr_none"], action: { kind: "done" } }));
    await assert.rejects(t.server.stack(agent, "nowhere" as "reply_later", {}));
    await t.server.me(agent);
    await t.server.listInboxes(agent);
    await t.server.counts(agent);
    await t.server.aiStatus(agent);
    await t.server.listRules(agent, box.id);
    assert.equal(await t.server.latestBrief(agent), null);
    assert.deepEqual(await said(), []);
    assert.equal((await t.host.db.select().from(agentLog)).length, 0);
  });

  test("words are one line, cut at their longest, never through a character", async () => {
    const rule = (text: string) => t.server.createRule(agent, { inboxId: box.id, text, match: { from: KNOWN.email }, then: [{ kind: "read" }] });
    await rule(`line\n\tone ${"ab ".repeat(100)}`);
    await rule(`${"x".repeat(AGENT_LOG_WORDS_MAX - 2)}😀😀`);
    await rule("y".repeat(AGENT_LOG_WORDS_MAX));
    const [first, second, third] = (await log()).reverse();
    assert.equal(first!.words!.length, AGENT_LOG_WORDS_MAX);
    assert.match(first!.words!, /^line one ab ab .*…$/);
    assert.equal(second!.words, `${"x".repeat(AGENT_LOG_WORDS_MAX - 2)}…`);
    assert.equal(third!.words, "y".repeat(AGENT_LOG_WORDS_MAX));
  });

  test("a search's words are made one line here, since a person's search may hold anything", async () => {
    await t.server.search(agent, { q: "boxes\n\tfrom\u0007 afar " });
    assert.deepEqual((await said()).map((entry) => entry.words), ["boxes from afar"]);
  });

  test("a search's filters read as they are typed", () => {
    assert.equal(searchWords({ q: "boxes", kinds: ["receipt", "invoice"], from: "fern way", to: "me", subject: "order", hasAttachment: true, after: "2026-11-01T00:00:00Z", before: "2026-11-16", unread: false }),
      `boxes kind:receipt kind:invoice from:"fern way" to:me subject:order has:attachment after:2026-11-01 before:2026-11-16 is:read`);
    assert.equal(searchWords({ hasAttachment: false, unread: true }), "-has:attachment is:unread");
    assert.equal(searchWords({ q: "  " }), "");
  });
});

describe("the same thing again", () => {
  const entries = async () => (await log()).map((entry) => [entry.at, entry.words, entry.count]);

  test("in the same hour of the clock is one entry with the last time; in the next hour another", async () => {
    // It is 09:30.
    await newMail();
    await t.server.home(agent, {});
    await t.tick(29 * MINUTE);
    await t.server.home(agent, {});
    assert.deepEqual(await entries(), [["2026-11-16T09:59:00Z", "home", 1]]);
    await t.tick(2 * MINUTE);
    await t.server.home(agent, {});
    assert.deepEqual(await entries(), [["2026-11-16T10:01:00Z", "home", 1], ["2026-11-16T09:59:00Z", "home", 1]]);
  });

  test("a list asked for again counts its longest answer, further pages add to it, and anything else adds up", async () => {
    for (let n = 0; n < 5; n++) await newMail();
    const page = await t.server.home(agent, { limit: 2 });
    await t.server.home(agent, { limit: 2 });
    assert.deepEqual((await said()).map((entry) => entry.count), [2]);
    const next = await t.server.home(agent, { limit: 2, cursor: page.nextCursor! });
    assert.deepEqual((await said()).map((entry) => entry.count), [4]);
    await t.server.home(agent, { limit: 2, cursor: next.nextCursor! });
    assert.deepEqual((await said()).map((entry) => entry.count), [5]);
    await t.server.home(agent, { limit: 3 });
    assert.deepEqual((await said()).map((entry) => entry.count), [5]);
    const [thread] = page.items;
    await t.server.thread(agent, thread!.id);
    await t.server.thread(agent, thread!.id);
    assert.deepEqual((await said()).map((entry) => [entry.kind, entry.count]), [["listed", 5], ["opened", 2]]);
  });

  test("so does a search, which names its inbox only when it looked in one", async () => {
    const { inbox: second } = await t.connect({ address: "also@log.example", agentAccess: true });
    const both = (await t.agent([box.id, second.id], "Both")).caller;
    const of = async () => (await log((both.actor as { agentId: string }).agentId)).map((entry) => [entry.inboxId, entry.count]);
    for (let n = 0; n < 3; n++) await newMail({ text: "Fragments" });
    const ask = { q: "fragments", limit: 2, inboxIds: [box.id, second.id] };
    const page = await t.server.search(both, ask);
    await t.server.search(both, ask);
    assert.deepEqual(await of(), [[undefined, 2]]);
    await t.server.search(both, { ...ask, cursor: page.nextCursor! });
    assert.deepEqual(await of(), [[undefined, 3]]);
    await t.tick(1);
    await t.server.search(both, { ...ask, inboxIds: [box.id, box.id] });
    assert.deepEqual(await of(), [[box.id, 2], [undefined, 3]]);
  });

  test("is another thing in another inbox, of another mail, in other words, and by another agent", async () => {
    const one = await newMail();
    const two = await newMail();
    const other = (await t.agent([box.id], "Other")).caller;
    await t.server.thread(agent, one.id);
    await t.server.thread(agent, two.id);
    await t.server.search(agent, { q: "one" });
    await t.server.search(agent, { q: "two" });
    await t.server.home(agent, {});
    await t.server.home(agent, { inboxId: box.id });
    await t.server.thread(other, one.id);
    assert.equal((await said()).length, 6);
    assert.equal((await log((other.actor as { agentId: string }).agentId)).length, 1);
  });
});

describe("reading it", () => {
  test("needs a person and an agent that is or was here", async () => {
    await assert.rejects(t.server.agentLog(agent, id, {}), (error) => error instanceof ServiceError && error.code === "needs_person");
    for (const which of ["dev_none", (t.person.actor as { deviceId: string }).deviceId]) {
      await assert.rejects(t.server.agentLog(t.person, which, {}), (error) => error instanceof ServiceError && error.code === "not_found", which);
    }
    await t.server.search(agent, { q: "one" });
    await t.server.revokeDevice(t.person, id);
    assert.deepEqual((await log()).map((entry) => entry.words), ["one"]);
  });

  test("a page at a time, the newest first, equal times by id, and none twice", async () => {
    // Written in no order: four at one time, two a minute later.
    const early = t.clock.now();
    const rows = ["b", "d", "a", "c", "f", "e"].map((name, n) => (
      { id: `log_${name}`, agentId: id, at: early + (n > 3 ? MINUTE : 0), kind: "searched" as const, inboxId: null, threadId: null, words: name, count: 1 }));
    await t.host.db.insert(agentLog).values(rows);
    const pages: string[] = [];
    let cursor: string | undefined;
    do {
      const page = await t.server.agentLog(t.person, id, { limit: 3, ...(cursor && { cursor }) });
      pages.push(page.items.map((entry) => entry.words).join(""));
      cursor = page.nextCursor;
    } while (cursor);
    // The second page is full and the last.
    assert.deepEqual(pages, ["fed", "cba"]);
    await assert.rejects(t.server.agentLog(t.person, id, { cursor: "nonsense" }), (error) => error instanceof ServiceError && error.code === "invalid");
  });

  test("a thread's subject is what it is now, and gone once the thread is", async () => {
    const mailbox = t.mailboxes.get(box.address)!;
    const thread = await newMail({ subject: "Fragments" });
    await t.server.thread(agent, thread.id);
    assert.equal((await log())[0]!.subject, "Fragments");
    mailbox.remove(mailbox.messages().find((message) => message.subject === "Fragments")!.ref);
    await t.sync(box);
    const [entry] = await log();
    assert.equal(entry!.threadId, thread.id);
    assert.equal("subject" in entry!, false);
  });

  const withFile = (subject: string, filename: string) => newMail({ subject, attachments: [{ id: "a", filename, mimeType: "text/plain", size: 2, inline: false, data: new TextEncoder().encode("hi") }] });
  const gone = async (subject: string): Promise<void> => {
    const mailbox = t.mailboxes.get(box.address)!;
    mailbox.remove(mailbox.messages().find((message) => message.subject === subject)!.ref);
    await t.sync(box);
  };

  test("the names of a thread's files and drafts go with its mail; what was done stays, and other mail's names", async () => {
    const [going, staying] = [await withFile("Severance", "severance.txt"), await withFile("Lunch", "menu.txt")];
    for (const thread of [going, staying]) {
      const message = await detail(thread);
      await t.server.fetchAttachment(agent, message.id, message.attachments[0]!.id);
      const draft = await t.server.saveDraft(agent, { inboxId: box.id, threadId: thread.id, to: [KNOWN], subject: `Re: ${thread.subject}`, body: "Yes" });
      await t.server.deleteDraft(agent, draft.id);
      await t.server.act(agent, { threadIds: [thread.id], action: { kind: "stack", stack: "reply_later" } });
    }
    await gone("Severance");
    const about = { inboxId: box.id, threadId: going.id, count: 1 };
    const kept = { inboxId: box.id, threadId: staying.id, subject: "Lunch", count: 1 };
    assert.deepEqual(await said(), [
      { kind: "file", ...about },
      { kind: "drafted", ...about },
      { kind: "undrafted", ...about },
      { kind: "acted", ...about, words: "stack:reply_later" },
      { kind: "file", ...kept, words: "menu.txt" },
      { kind: "drafted", ...kept, words: "Re: Lunch" },
      { kind: "undrafted", ...kept, words: "Re: Lunch" },
      { kind: "acted", ...kept, words: "stack:reply_later" },
    ]);
    const stored = JSON.stringify(await t.host.db.select().from(agentLog));
    assert.ok(stored.includes("menu.txt") && !/severance/i.test(stored), "no word of it is left in the store");
  });

  test("a file handed over while its thread's mail goes is noted without its name", async () => {
    const message = await detail(await withFile("Severance", "severance.txt"));
    const mailbox = t.mailboxes.get(box.address)!;
    const fetch = mailbox.fetchAttachment.bind(mailbox);
    // The provider's own call is async, so what this returns is waited for.
    mailbox.fetchAttachment = ((ref: string, id: string) => {
      const data = fetch(ref, id);
      return gone("Severance").then(() => data);
    }) as unknown as typeof mailbox.fetchAttachment;
    await t.server.fetchAttachment(agent, message.id, message.attachments[0]!.id);
    assert.deepEqual(await said(), [{ kind: "file", inboxId: box.id, threadId: message.threadId, count: 1 }]);
  });
});

describe("what is dropped", () => {
  const rows = async (which = id) => (await t.host.db.select().from(agentLog).where(eq(agentLog.agentId, which))).length;
  const fill = async (agentId: string, count: number, at: (n: number) => number) => {
    const values = Array.from({ length: count }, (_, n) => ({ id: `log_${agentId}_${String(n).padStart(6, "0")}`, agentId, at: at(n), kind: "searched" as const, words: `w${n}`, count: 1 }));
    await t.host.db.batch(insertChunks(agentLog, values).map((chunk) => t.host.db.insert(agentLog).values(chunk)) as unknown as Parameters<typeof t.host.db.batch>[0]);
  };

  test("entries older than 90 days, at a start and then as others are written, at most once an hour", async () => {
    // The start looked at half past nine.
    const later = t.clock.now() + HOUR + MINUTE;
    await fill(id, 3, (n) => later - AGENT_LOG_DAYS * DAY + (n - 1) * MINUTE);
    await t.server.search(agent, { q: "one" });
    assert.equal(await rows(), 4);
    await t.tick(HOUR + MINUTE);
    // The oldest is a minute past its time; the one of this very minute stays.
    await t.server.search(agent, { q: "two" });
    assert.equal(await rows(), 4);
    await t.tick(5 * MINUTE);
    await t.server.search(agent, { q: "three" });
    assert.equal(await rows(), 5);
    await t.server.stop();
    await t.server.start();
    assert.equal(await rows(), 3);
  });

  test("an agent's oldest beyond its newest 10,000, not another's", async () => {
    const other = ((await t.agent([box.id], "Other")).caller.actor as { agentId: string }).agentId;
    const now = t.clock.now();
    await fill(id, KEPT_OF_EACH + 20, (n) => now - 10 * DAY + n);
    await fill(other, 30, (n) => now - 20 * DAY + n);
    await t.tick(2 * HOUR);
    await t.server.search(agent, { q: "one" });
    assert.equal(await rows(), KEPT_OF_EACH);
    assert.equal(await rows(other), 30);
    const words = (await t.host.db.select({ words: agentLog.words }).from(agentLog).where(eq(agentLog.agentId, id))).map((row) => row.words);
    assert.ok(!words.includes("w20") && words.includes("w21") && words.includes("one"));
  });

  test("an inbox's with the inbox, though not what was across several", async () => {
    const { inbox: second } = await t.connect({ address: "also@log.example", agentAccess: true });
    await t.server.home(agent, { inboxId: box.id });
    await t.server.home(agent, {});
    await t.server.updateDevice(t.person, id, { levels: { [box.id]: "act", [second.id]: "act" } });
    await t.server.removeInbox(t.person, box.id);
    assert.deepEqual(await said(), [{ kind: "listed", words: "home", count: 0 }]);
  });
});

describe("nothing is handed out that isn't written down", () => {
  /** The table is gone: no entry can be written. */
  beforeEach(() => t.host.db.run("DROP TABLE agent_log"));

  test("a list, a search, a thread and a file aren't answered", async () => {
    const thread = await newMail({ attachments: [{ id: "a", filename: "plan.txt", mimeType: "text/plain", size: 2, inline: false, data: new TextEncoder().encode("hi") }] });
    const message = await detail(thread);
    await assert.rejects(t.server.home(agent, {}));
    await assert.rejects(t.server.search(agent, { q: "Mail" }));
    await assert.rejects(t.server.thread(agent, thread.id));
    await assert.rejects(t.server.fetchAttachment(agent, message.id, message.attachments[0]!.id));
    assert.equal((await t.server.home(t.person, {})).items.length, 1);
  });

  test("nor is a change told", async () => {
    const heard = listen(t, agent);
    await newMail();
    await t.server.whenIdle();
    heard.stop();
    assert.deepEqual(heard.events, []);
    assert.ok(t.errors.some((line) => /Couldn't note that an agent listens to changes/.test(line)));
  });
});
