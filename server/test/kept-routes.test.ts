// Mail that is kept from agents (docs/contract-agents.md) through every route an agent may call: what it holds, whose it
// is and that it is there are in none of the answers, counts and events, and nothing can be done to it or with it. Each
// route core names for agents has its requests here, so a new one fails until somebody has thought about it.

import assert from "node:assert/strict";
import { after, before, describe, test } from "node:test";
import { CATEGORIES, ROUTES, STACKS, type Caller, type Counts, type Draft, type Inbox, type MailEvent, type RouteName, type Thread } from "@usualmail/core";
import { eq } from "drizzle-orm";
import { actions, attachments, messages, threads } from "../src/db/index.ts";
import { createApp } from "../src/rest/app.ts";
import type { DeliverInput } from "../src/testing/index.ts";
import { DAY, historyFromKnown, HOUR, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

/** Words that are in every kept mail, its file and its drafts, and in nothing else. */
const SECRET = /zephyr|482913/i;
const BANK = { name: "Quay Bank", email: "no-reply@quaybank.example" };

let t: TestServer;
let box: Inbox;
let agent: { caller: Caller; token: string };
let app: ReturnType<typeof createApp>;
/** Kept threads by where a person put them, and ordinary ones beside them. */
const kept: Record<string, Thread> = {};
const open: Record<string, Thread> = {};
/** Every id that belongs to a kept thread: its messages, files, records and drafts too. */
const ids: string[] = [];
let answer: Draft;
let forward: Draft;
let file: { message: string; id: string };
let briefId: string;

const code = (rest: Partial<DeliverInput> = {}): DeliverInput => ({
  // The name beside the bank's address says something too, and is on none of its other mail.
  from: { ...BANK, name: "Quay Bank Zephyr" }, automated: true, subject: "Your Zephyr sign-in code", text: "Your code is 482913.",
  attachments: [{ id: "att", filename: "zephyr.txt", mimeType: "text/plain", size: 2, inline: false, data: new TextEncoder().encode("hi") }],
  ...rest,
});

async function call(token: string, method: string, path: string, body?: unknown): Promise<{ status: number; text: string }> {
  const answer = await app.request(path, {
    method,
    headers: { authorization: `Bearer ${token}`, ...(body !== undefined && { "content-type": "application/json" }) },
    ...(body !== undefined && { body: JSON.stringify(body) }),
  });
  return { status: answer.status, text: await answer.text() };
}
const asAgent = (method: string, path: string, body?: unknown) => call(agent.token, method, path, body);

/** Nothing of a kept mail: neither its words nor an id of its own. */
function saysNothing(text: string, where: string): void {
  assert.doesNotMatch(text, SECRET, where);
  for (const id of ids) assert.ok(!text.includes(id), `${where} names ${id}`);
}

before(async () => {
  t = await makeServer();
  app = createApp(t.server, { log: t.host.log, scheduler: t.clock });
  // The inbox knows the bank, so only one of its mails is held in Screening.
  const history = [historyFromKnown, { ...historyFromKnown, from: BANK, subject: "Welcome", text: "Hello" }];
  box = (await t.connect({ address: "me@kept.example", history, agentAccess: true, mailbox: { kind: "gmail" } })).inbox;
  agent = await t.agent([box.id]);
  // A rule of the person's, whose records are in Handled.
  await t.server.createRule(t.person, { inboxId: box.id, text: "Mail from Quay Bank is read", match: { from: BANK.email }, then: [{ kind: "read" }] });
  const act = (thread: Thread, action: Parameters<typeof t.server.act>[1]["action"]) => t.server.act(t.person, { threadIds: [thread.id], action });
  const later = new Date(t.clock.now() + DAY).toISOString();
  const places: Record<string, (thread: Thread) => Promise<unknown>> = {
    home: async () => {},
    code: (thread) => act(thread, { kind: "categorize", category: "otp" }),
    waiting: (thread) => act(thread, { kind: "come_back", at: later }),
    stack: (thread) => act(thread, { kind: "stack", stack: "reply_later" }),
    task: (thread) => act(thread, { kind: "task", task: { action: "Pay the rent" } }),
    owed: (thread) => t.host.db.update(threads).set({ answerOwedBy: "you" }).where(eq(threads.id, thread.id)),
    due: (thread) => t.host.db.update(threads).set({ answerOwedBy: "them" }).where(eq(threads.id, thread.id)),
    done: (thread) => act(thread, { kind: "done" }),
    screened: async () => {},
  };
  for (const [place, put] of Object.entries(places)) {
    const stranger = place === "screened";
    kept[place] = await t.receive(box, code({ subject: `Your Zephyr sign-in code ${place}`, ...(stranger && { from: { email: "who@zephyr-bank.example" } }) }));
    open[place] = await t.receive(box, { from: stranger ? { email: "who@elsewhere.example" } : KNOWN, subject: `Plain ${place}`, text: "Nothing of the kind." });
    assert.equal(kept[place].screened, stranger);
    await put(kept[place]);
    await put(open[place]);
  }
  const theirs = async (thread: Thread) => (await t.server.thread(t.person, thread.id)).messages[0]!;
  answer = await t.server.saveDraft(t.person, { inboxId: box.id, threadId: kept.home!.id, inReplyToMessageId: (await theirs(kept.home!)).id, to: [BANK], subject: "Re: Zephyr", body: "482913" });
  forward = await t.server.saveDraft(t.person, { inboxId: box.id, forwardOf: (await theirs(kept.home!)).id, to: [KNOWN], subject: "Fwd: Zephyr", body: "See below" });
  await t.server.saveDraft(t.person, { inboxId: box.id, threadId: open.home!.id, to: [KNOWN], subject: "Re: Plain", body: "Yes" });
  const [found] = await t.host.db.select().from(attachments).innerJoin(messages, eq(messages.id, attachments.messageId)).where(eq(messages.threadId, kept.home!.id));
  file = { message: found!.messages.id, id: found!.attachments.id };
  const highlights = [kept.home!, open.home!].map((thread) => ({ threadId: thread.id, line: thread === kept.home ? "Zephyr sent a code" : "Plain talk" }));
  briefId = (await t.server.writeBrief(t.person, {
    from: new Date(t.clock.now() - HOUR).toISOString(), to: new Date(t.clock.now() + HOUR).toISOString(), sections: [{ inboxId: box.id, highlights }],
  })).id;
  await t.server.whenIdle();
  for (const thread of Object.values(kept)) {
    ids.push(thread.id);
    for (const row of await t.host.db.select().from(messages).where(eq(messages.threadId, thread.id))) ids.push(row.id);
    for (const row of await t.host.db.select().from(actions).where(eq(actions.threadId, thread.id))) ids.push(row.id);
  }
  ids.push(answer.id, forward.id, file.id);
});
after(() => t.close());

/** What an agent asks of each route it may read; the ones that name a kept thread's own things answer `not_found`. */
const READS: Partial<Record<RouteName, () => string[]>> = {
  me: () => ["/v1/me"],
  listInboxes: () => ["/v1/inboxes"],
  home: () => ["/v1/home", `/v1/home?inboxId=${box.id}`],
  category: () => [...CATEGORIES.map((name) => `/v1/categories/${name}`), `/v1/categories/${CATEGORIES.join(",")}`],
  stack: () => STACKS.map((name) => `/v1/stacks/${name}`),
  waiting: () => ["/v1/waiting"],
  screening: () => ["/v1/screening"],
  tasks: () => ["/v1/tasks"],
  answers: () => ["/v1/answers?owedBy=you", "/v1/answers?owedBy=them"],
  counts: () => ["/v1/counts"],
  handled: () => ["/v1/handled", "/v1/handled?includeSilent=true&states=proposed,applied,undone,rejected,failed"],
  thread: () => Object.values(kept).map((thread) => `/v1/threads/${thread.id}`),
  search: () => ["zephyr", "482913", "sign-in", "from:quaybank", "subject:code", "has:attachment", "is:unread", "to:me", "filename:zephyr"].map((q) => `/v1/search?q=${encodeURIComponent(q)}`),
  attachment: () => [`/v1/messages/${file.message}/attachments/${file.id}`],
  listRules: () => [`/v1/inboxes/${box.id}/rules`],
  triageQueue: () => ["/v1/triage", `/v1/triage?inboxId=${box.id}`],
  listDrafts: () => ["/v1/drafts", `/v1/drafts?inboxId=${box.id}`],
  draftFile: () => [`/v1/drafts/${forward.id}/files/${file.id}`],
  aiStatus: () => ["/v1/ai/status"],
  latestBrief: () => ["/v1/briefs/latest"],
  brief: () => [`/v1/briefs/${briefId}`],
};
const OF_ITS_OWN: readonly RouteName[] = ["thread", "attachment", "draftFile"];
/** Read-only routes that answer something else than JSON, looked at below. */
const ELSEWHERE: readonly RouteName[] = ["events"];

test("every route an agent may read is here", () => {
  const readable = (Object.keys(ROUTES) as RouteName[]).filter((name) => ROUTES[name].method === "GET" && ROUTES[name].auth === "any");
  assert.deepEqual(readable.filter((name) => !ELSEWHERE.includes(name)).sort(), Object.keys(READS).sort());
});

describe("reading", () => {
  for (const name of Object.keys(READS) as RouteName[]) {
    test(`${name} says nothing of it`, async () => {
      for (const path of READS[name]!()) {
        const { status, text } = await asAgent("GET", path);
        assert.equal(status, OF_ITS_OWN.includes(name) ? 404 : 200, `${path}: ${text.slice(0, 200)}`);
        // A search says back how it was understood: the agent's own words.
        saysNothing(name === "search" ? JSON.stringify({ ...JSON.parse(text), understood: undefined }) : text, path);
      }
    });
  }

  test("a person finds it in all of them, so each had something to hide; only the triage queue has it for nobody", async () => {
    const silent: string[] = [];
    for (const name of Object.keys(READS) as RouteName[]) {
      const answers = await Promise.all(READS[name]!().map((path) => call(t.personToken, "GET", path)));
      assert.ok(answers.every((answer) => answer.status === 200), name);
      if (!answers.some((answer) => SECRET.test(answer.text) || ids.some((id) => answer.text.includes(id)) || name === "attachment" || name === "draftFile")) silent.push(name);
    }
    assert.deepEqual(silent.sort(), ["aiStatus", "counts", "listInboxes", "listRules", "me", "triageQueue"]);
  });

  test("the queue still has the ordinary thread nobody has decided", async () => {
    const queue = await t.server.triageQueue(agent.caller, {});
    assert.ok(queue.some(({ thread }) => thread.id === open.home!.id));
    assert.ok(queue.every(({ thread }) => !ids.includes(thread.id)));
  });

  test("its counts are the lengths of its own lists", async () => {
    const lists: Record<string, Counts> = { person: await t.server.counts(t.person), agent: await t.server.counts(agent.caller) };
    for (const [who, caller] of [["person", t.person], ["agent", agent.caller]] as const) {
      const { all } = lists[who]!;
      const length = async (page: Promise<{ items: unknown[] }>) => (await page).items.length;
      assert.equal(all.home, await length(t.server.home(caller, {})));
      assert.equal(all.waiting, await length(t.server.waiting(caller, {})));
      assert.equal(all.screened, await length(t.server.screening(caller, {})));
      assert.equal(all.tasks, await length(t.server.tasks(caller, {})));
      assert.equal(all.answers.you, await length(t.server.answers(caller, { owedBy: "you" })));
      assert.equal(all.answers.them, await length(t.server.answers(caller, { owedBy: "them" })));
      for (const stack of STACKS) assert.equal(all.stacks[stack], await length(t.server.stack(caller, stack, {})), stack);
      for (const category of CATEGORIES) assert.equal(all.categories[category], await length(t.server.category(caller, category, {})), category);
    }
    // Each place has one of either for a person, and the ordinary one for the agent; but what is filed as a code is a code.
    const { person, agent: theirs } = lists as { person: Counts; agent: Counts };
    assert.deepEqual([person.all.waiting, person.all.tasks, person.all.screened, person.all.stacks.reply_later, person.all.categories.otp], [2, 2, 2, 2, 2]);
    assert.deepEqual([theirs.all.waiting, theirs.all.tasks, theirs.all.screened, theirs.all.stacks.reply_later, theirs.all.categories.otp], [1, 1, 1, 1, 0]);
    assert.equal(person.version, theirs.version);
  });

  test("a brief it reads leaves out the lines about it, and keeps the rest", async () => {
    const brief = await t.server.brief(agent.caller, briefId);
    assert.deepEqual(brief.sections[0]!.highlights.map((line) => line.threadId), [open.home!.id]);
    assert.equal((await t.server.brief(t.person, briefId)).sections[0]!.highlights.length, 2);
  });

  test("the people a search finds are counted and named by the mail it may see", async () => {
    const people = async (caller: Caller) => (await t.server.search(caller, { q: "quay" })).people ?? [];
    assert.ok((await people(t.person)).some((person) => person.name === "Quay Bank Zephyr" && person.threads > 1));
    // The bank's welcome is ordinary mail, and is all the agent hears of.
    assert.deepEqual((await people(agent.caller)).map((person) => [person.email, person.name, person.threads]), [[BANK.email, BANK.name, 1]]);
  });
});

/** The same words for what isn't there, so an answer doesn't say that it is. */
describe("doing", () => {
  const refused = (status: number, code: string) => async (method: string, path: string, body?: unknown) => {
    const answer = await asAgent(method, path, body);
    assert.equal(answer.status, status, `${method} ${path}: ${answer.text}`);
    assert.equal(JSON.parse(answer.text).error.code, code);
    assert.doesNotMatch(answer.text, SECRET);
  };
  const missing = refused(404, "not_found");
  const invalid = refused(400, "invalid");
  const before = async () => JSON.stringify(await Promise.all(Object.values(kept).map((thread) => t.server.thread(t.person, thread.id))));

  test("no action, decision or undoing reaches it, alone or among others", async () => {
    const was = await before();
    for (const thread of Object.values(kept)) {
      await missing("POST", "/v1/actions", { threadIds: [thread.id], action: { kind: "read" } });
      await missing("POST", "/v1/actions", { threadIds: [open.home!.id, thread.id], action: { kind: "done" } });
      await missing("POST", "/v1/triage/decisions", { decisions: [{ threadId: thread.id, category: "conversation", reason: "A guess" }] });
    }
    const [record] = await t.host.db.select().from(actions).where(eq(actions.threadId, kept.stack!.id));
    await missing("POST", `/v1/actions/${record!.id}/undo`);
    assert.equal(await before(), was);
    assert.equal((await t.server.thread(t.person, open.home!.id)).thread.done, false);
  });

  test("a batch with some of it is undone where the agent may see; one with nothing else isn't there", async () => {
    const both = await t.server.act(t.person, { threadIds: [open.home!.id, kept.home!.id], action: { kind: "stack", stack: "set_aside" } });
    const batch = both.records[0]!.batch!;
    assert.deepEqual(JSON.parse((await asAgent("POST", "/v1/actions/undo", { batch })).text), { undone: 1, left: [] });
    assert.equal((await t.server.thread(t.person, open.home!.id)).thread.stack, undefined);
    assert.equal((await t.server.thread(t.person, kept.home!.id)).thread.stack, "set_aside");
    await missing("POST", "/v1/actions/undo", { batch: (await t.server.act(t.person, { threadIds: [kept.home!.id, kept.owed!.id], action: { kind: "stack", stack: "reply_later" } })).records[0]!.batch });
    await t.server.act(t.person, { threadIds: [kept.home!.id, kept.owed!.id], action: { kind: "unstack" } });
  });

  test("no draft answers it, passes it on or touches one that does", async () => {
    const [message] = (await t.server.thread(t.person, kept.home!.id)).messages;
    const draft = { inboxId: box.id, to: [KNOWN], subject: "Hello", body: "Hi" };
    await invalid("POST", "/v1/drafts", { ...draft, threadId: kept.home!.id });
    await invalid("POST", "/v1/drafts", { ...draft, forwardOf: message!.id });
    await invalid("POST", "/v1/drafts", { ...draft, threadId: open.home!.id, inReplyToMessageId: message!.id });
    for (const theirs of [answer, forward]) {
      await missing("POST", "/v1/drafts", { ...draft, id: theirs.id });
      await missing("DELETE", `/v1/drafts/${theirs.id}`);
      await missing("DELETE", `/v1/drafts/${theirs.id}/files/${file.id}`);
      await missing("POST", `/v1/drafts/${theirs.id}/files?name=a.txt`, { a: 1 });
    }
    assert.equal((await t.server.listDrafts(t.person, {})).items.length, 3);
  });

  test("an agent's own brief can't name it", async () => {
    const at = (offset: number) => new Date(t.clock.now() + offset).toISOString();
    const brief = (threadId: string) => ({ from: at(-HOUR), to: at(HOUR), sections: [{ inboxId: box.id, highlights: [{ threadId, line: "A line" }] }] });
    await invalid("POST", "/v1/briefs", brief(kept.home!.id));
    assert.equal((await asAgent("POST", "/v1/briefs", brief(open.home!.id))).status, 200);
  });
});

describe("hearing of changes", () => {
  const about = (events: MailEvent[], id: string) => events.filter((event) => JSON.stringify(event).includes(id)).map((event) => event.type);

  test("an agent hears nothing of it, not that a code came nor that a person did something with one", async () => {
    const heard = listen(t, agent.caller);
    const person = listen(t);
    const fresh = await t.receive(box, code({ subject: "Your new Zephyr sign-in code" }));
    await t.server.act(t.person, { threadIds: [kept.home!.id], action: { kind: "stack", stack: "reply_later" } });
    const draft = await t.server.saveDraft(t.person, { inboxId: box.id, threadId: fresh.id, to: [BANK], subject: "Re: Zephyr", body: "482913" });
    await t.tick();
    heard.stop();
    person.stop();
    assert.doesNotMatch(JSON.stringify(heard.events), SECRET);
    for (const id of [fresh.id, kept.home!.id, draft.id]) assert.deepEqual(about(heard.events, id), []);
    assert.ok(about(person.events, fresh.id).includes("thread.changed"));
    assert.ok(about(person.events, kept.home!.id).includes("action.recorded"));
    assert.deepEqual(about(person.events, draft.id), ["draft.changed"]);
    // Its counts are its own.
    const counts = (events: MailEvent[]) => events.filter((event) => event.type === "counts.changed").at(-1)!.counts;
    assert.deepEqual(counts(heard.events).all, (await t.server.counts(agent.caller)).all);
    assert.deepEqual(counts(person.events).all, (await t.server.counts(t.person)).all);
    assert.notDeepEqual(counts(heard.events).all, counts(person.events).all);
  });

  test("a thread it may have seen is gone, said once; it is there again when nothing keeps it any more", async () => {
    const seen = await t.receive(box, { from: BANK, automated: true, subject: "Your account", text: "Welcome." });
    const { key } = (await t.host.db.select({ key: threads.threadKey }).from(threads).where(eq(threads.id, seen.id)).get())!;
    // One listens from before the code came, one only after: it may have read the thread in a list.
    const [early, late] = [listen(t, agent.caller), listen(t, agent.caller)];
    const code = await t.receive(box, { from: BANK, automated: true, subject: "Your account", text: "Your code is 77120.", threadKey: key });
    assert.equal(code.id, seen.id);
    late.stop();
    const after = listen(t, agent.caller);
    for (const kind of ["read", "unread", "done"] as const) await t.server.act(t.person, { threadIds: [seen.id], action: { kind } });
    await t.server.whenIdle();
    for (const heard of [early, after]) assert.deepEqual(about(heard.events, seen.id), ["thread.removed"]);
    const mailbox = t.mailboxes.get(box.address)!;
    mailbox.remove(mailbox.messages().find((message) => message.text?.includes("77120"))!.ref);
    await t.sync(box);
    early.stop();
    after.stop();
    for (const heard of [early, after]) assert.equal(about(heard.events, seen.id).at(-1), "thread.changed");
  });

  test("its counts are sent when they changed for it, not when only people's did", async () => {
    const counts = (events: MailEvent[]) => events.filter((event) => event.type === "counts.changed").length;
    const heard = listen(t, agent.caller);
    const person = listen(t);
    const plain = await t.receive(box, { from: KNOWN, subject: "A plain one that counts", text: "Hello" });
    await t.tick();
    assert.deepEqual([counts(heard.events), counts(person.events)], [1, 1]);
    await t.receive(box, code({ subject: "Yet another Zephyr sign-in code" }));
    await t.tick();
    assert.deepEqual([counts(heard.events), counts(person.events)], [1, 2]);
    await t.server.act(t.person, { threadIds: [plain.id], action: { kind: "done" } });
    await t.tick();
    assert.deepEqual([counts(heard.events), counts(person.events)], [2, 3]);
    heard.stop();
    person.stop();
  });

  test("of ordinary mail it hears everything, in the order it happened", async () => {
    const heard = listen(t, agent.caller);
    const fresh = await t.receive(box, { from: KNOWN, subject: "Another plain one", text: "Hello" });
    await t.server.act(t.person, { threadIds: [fresh.id], action: { kind: "done" } });
    const draft = await t.server.saveDraft(t.person, { inboxId: box.id, threadId: fresh.id, to: [KNOWN], subject: "Re: Another", body: "Yes" });
    await t.server.deleteDraft(t.person, draft.id);
    await t.server.whenIdle();
    heard.stop();
    const told = about(heard.events, fresh.id);
    assert.equal(told[0], "thread.changed");
    assert.ok(told.indexOf("action.recorded") > 0);
    assert.deepEqual(about(heard.events, draft.id), ["draft.changed", "draft.removed"]);
    assert.ok(heard.events.findIndex((event) => event.type === "draft.changed") > heard.events.findIndex((event) => event.type === "action.recorded"));
  });

  test("one that takes longer to look up still comes first, and nothing comes once it stopped listening", async () => {
    const draft = await t.server.saveDraft(t.person, { inboxId: box.id, to: [KNOWN], subject: "Boxes", body: "Yes" });
    const heard = listen(t, agent.caller);
    await t.server.whenIdle();
    t.host.events.publish({ type: "draft.changed", draft });
    t.host.events.publish({ type: "triage.pending", inboxId: box.id, count: 1 });
    await t.server.whenIdle();
    assert.deepEqual(heard.events.map((event) => event.type), ["draft.changed", "triage.pending"]);
    // Stopped while the next one is being looked up.
    t.host.events.publish({ type: "draft.changed", draft });
    for (let turn = 0; turn < 3; turn++) await Promise.resolve();
    heard.stop();
    await t.server.whenIdle();
    assert.equal(heard.events.length, 2);
  });
});
