// What an agent is answered when a code arrives while the server is answering it (docs/contract-agents.md, "Kept from
// agents"): an answer reads a thread first and its words after, and reads take no lock, so a sync may store a code
// between the two. Each test stores one at that very moment, which waiting for luck would seldom hit.

import assert from "node:assert/strict";
import { Sqlite3Client } from "@libsql/client/sqlite3";
import { afterEach, beforeEach, test } from "node:test";
import type { Caller, Inbox, Thread } from "@usualmail/core";
import { eq } from "drizzle-orm";
import { messages, threads } from "../src/db/index.ts";
import { historyFromKnown, KNOWN, makeServer, START, type TestServer } from "./helpers.ts";

/** What waits for a statement: it runs once, just before the first one whose SQL it names. */
let waiting: { sql: RegExp; run: () => Promise<unknown> } | null = null;
const justBefore = (sql: RegExp, run: () => Promise<unknown>): void => void (waiting = { sql, run });

type Method = (this: unknown, ...args: unknown[]) => Promise<unknown>;
const textOf = (statement: unknown): string => (typeof statement === "string" ? statement : Array.isArray(statement) ? statement.map(textOf).join("; ") : (statement as { sql: string }).sql);
const methods = Sqlite3Client.prototype as unknown as Record<"execute" | "batch", Method>;
for (const name of ["execute", "batch"] as const) {
  const plain = methods[name];
  methods[name] = async function (...args) {
    const now = waiting?.sql.test(textOf(args[0])) ? waiting : null;
    if (now) {
      waiting = null;
      await now.run();
    }
    return plain.apply(this, args);
  };
}

const CODE = "482913";
let t: TestServer;
let box: Inbox;
let agent: Caller;
let known: Thread;

beforeEach(async () => {
  t = await makeServer();
  box = (await t.connect({ address: "me@kept.example", history: [historyFromKnown], agentAccess: true })).inbox;
  agent = (await t.agent([box.id])).caller;
  known = await t.receive(box, { from: KNOWN, automated: true, subject: "Your account at Acme", text: "Welcome to Acme." });
});
afterEach(async () => {
  assert.equal(waiting, null, "the moment the test waited for never came");
  await t.close();
});

const keyOf = async (id: string): Promise<string> => (await t.host.db.select({ key: threads.threadKey }).from(threads).where(eq(threads.id, id)).get())!.key!;
/** A code joins the thread the agent was just let see. */
async function codeJoins(): Promise<void> {
  t.mailboxes.get(box.address)!.deliver({ from: KNOWN, automated: true, subject: "Your account at Acme", text: `Your Acme code is ${CODE}.`, threadKey: await keyOf(known.id) });
  await t.sync(box);
}
/** Its mail is about to be read. */
const READS_MAIL = /^select .* from "messages" where "messages"\."thread_id" IN /;

test("a thread it opens: none of it, once a code has joined it; a person has all of it", async () => {
  justBefore(READS_MAIL, codeJoins);
  await assert.rejects(t.server.thread(agent, known.id), { code: "not_found" });
  justBefore(READS_MAIL, codeJoins);
  assert.match(JSON.stringify(await t.server.thread(t.person, known.id)), new RegExp(CODE));
});

test("a search: neither the thread nor the words around the match", async () => {
  justBefore(/snippet\(search_index/, codeJoins);
  const found = await t.server.search(agent, { q: "Acme" });
  assert.deepEqual(found.items, []);
  assert.doesNotMatch(JSON.stringify(found), new RegExp(CODE));
});

test("the triage queue: not what just got a code", async () => {
  assert.deepEqual((await t.server.triageQueue(agent, {})).map((item) => item.thread.id), [known.id]);
  justBefore(READS_MAIL, codeJoins);
  assert.deepEqual(await t.server.triageQueue(agent, {}), []);
});

test("a thread whose mail is stored and not yet counted: closed from the moment the code is there", async () => {
  // After a message is stored, or changed, the server reads the whole thread to work out what it shows.
  const COUNTS = /^select .* from "messages" where "messages"\."thread_id" = \? order by/;
  const answers: unknown[] = [];
  const ask = async () => answers.push(await t.server.thread(agent, known.id).then(() => "open", (error: { code: string }) => error.code));
  const [stored] = await t.host.db.select().from(messages).where(eq(messages.threadId, known.id));
  justBefore(COUNTS, ask);
  t.mailboxes.get(box.address)!.deliver({
    from: KNOWN, automated: true, ref: stored!.ref, messageId: stored!.messageId!, threadKey: await keyOf(known.id), date: START,
    subject: "Your account at Acme", text: `Your Acme code is ${CODE}.`,
  });
  await t.sync(box);
  known = await t.receive(box, { from: KNOWN, automated: true, subject: "Your account at Lumen", text: "Welcome to Lumen." });
  justBefore(COUNTS, ask);
  await codeJoins();
  assert.deepEqual(answers, ["not_found", "not_found"]);
});

test("a list: a new thread that opens with a code isn't in it before its mail is stored either", async () => {
  let subjects: string[] = [];
  justBefore(/^insert into "messages"/, async () => {
    // The thread is there by now, and its mail isn't.
    assert.equal((await t.host.db.select().from(threads).where(eq(threads.subject, `${CODE} is your code`))).length, 1);
    subjects = (await t.server.home(agent, {})).items.map((item) => item.subject);
  });
  await t.receive(box, { from: KNOWN, automated: true, subject: `${CODE} is your code`, text: `Use ${CODE} to sign in.` });
  assert.deepEqual(subjects, ["Your account at Acme"]);
});
