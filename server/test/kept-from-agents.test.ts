// Which threads no agent sees (docs/contract-agents.md, "Kept from agents"; src/service/kept.ts): the condition on a row
// and in SQL, what a message that joins a thread counts, and both through the whole server as mail arrives, is sorted by
// the AI, a rule or a person, and is reported again with other words. Every route an agent has: kept-routes.test.ts.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { CATEGORIES, SCREENING_PASSES, type Inbox, type Thread } from "@usualmail/core";
import { eq, inArray } from "drizzle-orm";
import { LETS_IN, type LetsIn } from "../src/codes/lets-in.ts";
import { messages, threads, type ThreadRow } from "../src/db/index.ts";
import { insertChunks } from "../src/db/params.ts";
import { agentsMaySee, isKept, keptWhere, markOf, type KeptParts } from "../src/service/kept.ts";
import { MailServer } from "../src/service/server.ts";
import type { DeliverInput } from "../src/testing/index.ts";
import { at, historyFromKnown, HOUR, KNOWN, makeServer, type TestServer } from "./helpers.ts";

const { nothing, may, says } = LETS_IN;
const parts = (rest: Partial<KeptParts> = {}): KeptParts => ({ category: "unknown", categorizedBy: null, skippedScreening: null, letsIn: nothing, ...rest });

let t: TestServer;
beforeEach(async () => {
  t = await makeServer();
});
afterEach(() => t.close());

describe("the condition", () => {
  test("a code by its category, whoever chose it", () => {
    for (const categorizedBy of [null, "ai", "person", "rule", "mailbox", "agent"] as const) assert.equal(isKept(parts({ category: "otp", categorizedBy })), true);
    assert.equal(isKept(parts({ category: "notification", categorizedBy: "ai" })), false);
  });

  test("mail that skipped Screening as a way in itself, and no other", () => {
    const kept = SCREENING_PASSES.filter((pass) => isKept(parts({ category: "notification", categorizedBy: "ai", skippedScreening: pass })));
    assert.deepEqual([...kept].sort(), ["account", "code", "email_confirmation", "sign_in"]);
  });

  test("mail that says it is one, whatever anybody made of it", () => {
    for (const category of CATEGORIES) {
      for (const categorizedBy of [null, "ai", "person", "rule", "mailbox", "agent"] as const) assert.equal(isKept(parts({ category, categorizedBy, letsIn: says })), true);
    }
  });

  test("mail that may be one, until the AI, a person or an agent decided, or a rule or the mailbox filed it as an invoice or a receipt", () => {
    const kept = (category: Thread["category"], categorizedBy: KeptParts["categorizedBy"]) => isKept(parts({ category, categorizedBy, letsIn: may }));
    assert.equal(kept("unknown", null), true);
    // An agent only ever files what it was let see, so filing it can't hide it from the agent, nor let it in anywhere.
    for (const by of ["ai", "person", "agent"] as const) for (const category of ["conversation", "newsletter", "receipt", "notification"] as const) assert.equal(kept(category, by), false);
    for (const by of ["rule", "mailbox"] as const) {
      assert.equal(kept("receipt", by), false);
      assert.equal(kept("invoice", by), false);
      assert.equal(kept("notification", by), true);
      assert.equal(kept("newsletter", by), true);
    }
  });

  test("in SQL it is the same for every thread there can be, and turned round it is the rest", async () => {
    const { inbox } = await t.connect({ address: "me@kept.example" });
    const rows: Array<typeof threads.$inferInsert> = [];
    for (const category of CATEGORIES) {
      for (const categorizedBy of [null, "ai", "person", "rule", "mailbox", "agent"] as const) {
        for (const skippedScreening of [null, ...SCREENING_PASSES]) {
          for (const letsIn of [nothing, may, says]) {
            const id = `thr_${rows.length}`;
            rows.push({
              id, inboxId: inbox.id, threadKey: id, subject: "s", snippet: "", participants: [], lastMessageAt: 0, messageCount: 1, unread: false, hasAttachments: false, done: false,
              createdAt: 0, category, categorizedBy, skippedScreening, letsIn,
            });
          }
        }
      }
    }
    const { db } = t.host;
    for (const chunk of insertChunks(threads, rows)) await db.insert(threads).values(chunk);
    const want = (kept: boolean) => rows.filter((row) => isKept(row as ThreadRow) === kept).map((row) => row.id).sort();
    const got = async (where: ReturnType<typeof keptWhere>) => (await db.select({ id: threads.id }).from(threads).where(where)).map((row) => row.id).sort();
    assert.equal(rows.length, CATEGORIES.length * 6 * (SCREENING_PASSES.length + 1) * 3);
    assert.deepEqual(await got(keptWhere()), want(true));
    assert.deepEqual(await got(agentsMaySee()), want(false));
  });
});

test("what a message that joins counts: the inbox's own nothing; what it only may hold for good where somebody had decided", () => {
  const mail = (subject: string, text: string, outgoing = false) => ({ subject, text, html: null, listId: null, automated: true, outgoing });
  const code = mail("Your sign-in code", "It is 482913");
  const perhaps = mail("Your order", "Your code is 482913");
  const news = mail("News", "Nothing much");
  const decided = parts({ category: "notification", categorizedBy: "ai" });
  assert.equal(markOf(parts(), code), says);
  assert.equal(markOf(parts(), { ...code, outgoing: true }), nothing);
  assert.equal(markOf(parts(), perhaps), may);
  // Decided before this mail came, about mail that had shown nothing of the kind.
  assert.equal(markOf(decided, perhaps), says);
  assert.equal(markOf(decided, news), nothing);
  // The decision was about such mail already, so more of it changes nothing.
  assert.equal(markOf({ ...decided, letsIn: may }, perhaps), may);
  assert.equal(markOf(parts({ category: "receipt", categorizedBy: "rule" }), perhaps), says);
  assert.equal(markOf(parts({ category: "newsletter", categorizedBy: "rule" }), perhaps), may);
  // What an agent decided before it came lets that agent see none of it.
  assert.equal(markOf(parts({ category: "notification", categorizedBy: "agent" }), perhaps), says);
});

describe("as mail arrives", () => {
  let box: Inbox;
  let agent: Awaited<ReturnType<TestServer["agent"]>>["caller"];

  /** From somebody the inbox knows, so nothing waits in Screening. */
  const mail = (rest: Omit<DeliverInput, "from">): DeliverInput => ({ from: KNOWN, automated: true, ...rest });
  const seen = async (id: string): Promise<Thread> => (await t.server.thread(t.person, id)).thread;
  const agentSees = async (id: string): Promise<boolean> => t.server.thread(agent, id).then(() => true, () => false);
  /** Both sides of it at once: the person's word on the thread, and what the agent is answered. */
  const kept = async (id: string): Promise<boolean> => {
    const said = (await seen(id)).keptFromAgents === true;
    assert.equal(await agentSees(id), !said, "what a person is told and what an agent sees differ");
    return said;
  };

  beforeEach(async () => {
    box = (await t.connect({ address: "me@kept.example", history: [historyFromKnown], agentAccess: true, mailbox: { kind: "gmail" } })).inbox;
    agent = (await t.agent([box.id])).caller;
  });

  test("a code is kept from its first moment, with the AI off, and stays so whatever anybody files it under", async () => {
    const thread = await t.receive(box, mail({ subject: "Your sign-in code", text: "It is 482913" }));
    assert.equal(thread.keptFromAgents, true);
    assert.equal(await kept(thread.id), true);
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "categorize", category: "receipt" } });
    assert.equal(await kept(thread.id), true);
  });

  test("ordinary mail isn't, and doesn't say so", async () => {
    const thread = await t.receive(box, mail({ subject: "Fragments for tonight", text: "Shall we?", automated: false }));
    assert.equal("keptFromAgents" in thread, false);
    assert.equal(await kept(thread.id), false);
  });

  test("mail that may hold one is kept until the AI has decided what it is", async () => {
    t.models.choose = () => "notification";
    const thread = await t.receive(box, mail({ subject: "Your parcel", text: "Pickup code: 48291." }));
    assert.equal(await kept(thread.id), true);
    await t.aiOn();
    await t.tick(5_000);
    assert.equal((await seen(thread.id)).category, "notification");
    assert.equal(await kept(thread.id), false);
  });

  test("and until a person did", async () => {
    const thread = await t.receive(box, mail({ subject: "Your parcel", text: "Pickup code: 48291." }));
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "categorize", category: "notification" } });
    assert.equal(await kept(thread.id), false);
    // Later mail of the kind changes nothing: they decided about such mail.
    await t.receive(box, mail({ subject: "Your parcel", text: "Pickup code: 77120.", threadKey: await keyOf(thread.id) }));
    assert.equal(await kept(thread.id), false);
  });

  test("a later code in a thread that had shown none hides all of it, though somebody had decided", async () => {
    const thread = await t.receive(box, mail({ subject: "Your account at Acme", text: "Welcome." }));
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "categorize", category: "notification" } });
    assert.equal(await kept(thread.id), false);
    await t.receive(box, mail({ subject: "Your account at Acme", text: "Your code is 482913.", threadKey: await keyOf(thread.id) }));
    assert.equal(await kept(thread.id), true);
    // Ordinary mail after it doesn't uncover it.
    await t.receive(box, mail({ subject: "Your account at Acme", text: "Thanks for being here.", threadKey: await keyOf(thread.id) }));
    assert.equal(await kept(thread.id), true);
  });

  test("what the inbox itself writes about a code hides nothing", async () => {
    const mailbox = t.mailboxes.get(box.address)!;
    const thread = await t.receive(box, mail({ subject: "Dinner", text: "Shall we?", automated: false }));
    mailbox.deliver({ from: { email: box.address }, to: [KNOWN], subject: "Re: Dinner", text: "Yes. Your sign-in code is 482913.", outgoing: true, threadKey: await keyOf(thread.id), date: at(HOUR) });
    await t.sync(box);
    assert.equal((await seen(thread.id)).messageCount, 2);
    assert.equal(await kept(thread.id), false);
  });

  test("one the inbox passes on is kept as the first one was, here or in another app; an ordinary one isn't", async () => {
    const mailbox = t.mailboxes.get(box.address)!;
    const original = async (rest: Omit<DeliverInput, "from">) => (await t.server.thread(t.person, (await t.receive(box, mail(rest))).id)).messages[0]!;
    const passOn = async (messageId: string, subject: string): Promise<Thread> => {
      const draft = await t.server.saveDraft(t.person, { inboxId: box.id, forwardOf: messageId, to: [KNOWN], subject, body: "Can you do this one?" });
      await t.server.sendDraft(t.person, draft.id);
      await t.server.whenIdle();
      await t.sync(box);
      return t.threadBySubject(subject);
    };
    const code = await original({ subject: "Your sign-in code", text: "It is 482913" });
    assert.equal(await kept((await passOn(code.id, "Fwd: Your sign-in code")).id), true);
    assert.equal(await kept((await passOn(code.id, "Can you do this?")).id), true, "whatever the person calls it");
    const lunch = await original({ subject: "Lunch", text: "Friday?" });
    assert.equal(await kept((await passOn(lunch.id, "Fwd: Lunch")).id), false);
    mailbox.deliver({ from: { email: box.address }, to: [KNOWN], subject: "WG: Your password", text: "Here: https://acme.example/reset", outgoing: true, date: at(HOUR) });
    await t.sync(box);
    assert.equal(await kept((await t.threadBySubject("WG: Your password")).id), true);
  });

  test("an agent keeps sight of what it files, and may take that back; a code after it is kept from it", async () => {
    const thread = await t.receive(box, mail({ subject: "Your parcel", text: "Pickup code: 48291." }));
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "categorize", category: "notification" } });
    const { records } = await t.server.act(agent, { threadIds: [thread.id], action: { kind: "categorize", category: "receipt" } });
    assert.equal(await kept(thread.id), false);
    await t.server.undo(agent, records[0]!.id);
    assert.equal(await kept(thread.id), false);
    const other = await t.receive(box, mail({ subject: "Your account at Acme", text: "Welcome." }));
    await t.server.act(agent, { threadIds: [other.id], action: { kind: "categorize", category: "receipt" } });
    await t.receive(box, mail({ subject: "Your account at Acme", text: "Your code is 482913.", threadKey: await keyOf(other.id) }));
    assert.equal(await kept(other.id), true);
  });

  test("an agent that keeps asking while a batch is stored never reads a code in it, in a new thread, a known one or a changed mail", async () => {
    const mailbox = t.mailboxes.get(box.address)!;
    const known = await t.receive(box, mail({ subject: "Your account at Acme", text: "Welcome." }));
    const changed = await t.receive(box, mail({ subject: "Hello from Acme", text: "Welcome." }));
    const [stored] = await t.host.db.select().from(messages).where(eq(messages.threadId, changed.id));
    mailbox.deliver(mail({ ref: stored!.ref, messageId: stored!.messageId!, threadKey: await keyOf(changed.id), date: at(0), subject: "Hello from Acme", text: "Your code is 482913." }));
    mailbox.deliver(mail({ subject: "Your account at Acme", text: "Your code is 482913.", threadKey: await keyOf(known.id) }));
    mailbox.deliver(mail({ subject: "482913 is your code", text: "Your code is 482913." }));
    for (let n = 0; n < 20; n++) mailbox.deliver({ from: KNOWN, subject: `Plain ${n}`, text: "Nothing of the kind." });
    let storing = true;
    const said: string[] = [];
    const keepAsking = async (ask: () => Promise<unknown>) => {
      while (storing) {
        said.push(JSON.stringify(await ask().catch(() => null)));
        await new Promise((resolve) => setImmediate(resolve));
      }
    };
    const asking = [
      keepAsking(() => t.server.thread(agent, known.id)),
      keepAsking(() => t.server.thread(agent, changed.id)),
      keepAsking(async () => {
        const { items } = await t.server.home(agent, { limit: 3 });
        return [items, await Promise.all(items.map((item) => t.server.thread(agent, item.id).catch(() => null)))];
      }),
    ];
    await t.sync(box);
    storing = false;
    await Promise.all(asking);
    assert.ok(said.length > 20, `asked ${said.length} times`);
    assert.deepEqual(said.filter((answer) => answer.includes("482913")), []);
    assert.equal((await t.server.home(t.person, {})).items.filter((item) => item.keptFromAgents).length, 3);
  });

  test("a mail reported again with other words is judged by those", async () => {
    const mailbox = t.mailboxes.get(box.address)!;
    const thread = await t.receive(box, mail({ subject: "Hello from Acme", text: "Welcome." }));
    assert.equal(await kept(thread.id), false);
    const [stored] = await t.host.db.select().from(messages).where(eq(messages.threadId, thread.id));
    const again = { ref: stored!.ref, messageId: stored!.messageId!, threadKey: await keyOf(thread.id), date: at(0) };
    mailbox.deliver(mail({ ...again, subject: "Your sign-in code", text: "Your sign-in code is 482913." }));
    await t.sync(box);
    assert.equal((await seen(thread.id)).messageCount, 1);
    assert.equal(await kept(thread.id), true);
    mailbox.deliver(mail({ ...again, subject: "Hello from Acme", text: "Welcome back." }));
    await t.sync(box);
    assert.equal(await kept(thread.id), false);
  });

  test("once the mail that held it left the mailbox, the rest of the thread is there again", async () => {
    const mailbox = t.mailboxes.get(box.address)!;
    const thread = await t.receive(box, mail({ subject: "Your account at Acme", text: "Welcome." }));
    await t.receive(box, mail({ subject: "Your account at Acme", text: "Your password reset link: https://acme.example/r", threadKey: await keyOf(thread.id) }));
    assert.equal(await kept(thread.id), true);
    const stored = await t.host.db.select().from(messages).where(eq(messages.threadId, thread.id));
    mailbox.remove(stored.find((message) => message.text?.includes("reset"))!.ref);
    await t.sync(box);
    assert.equal((await seen(thread.id)).messageCount, 1);
    assert.equal(await kept(thread.id), false);
  });

  async function keyOf(id: string): Promise<string> {
    return (await t.host.db.select({ key: threads.threadKey }).from(threads).where(eq(threads.id, id)).get())!.key;
  }
});

describe("mail stored before the server looked for it", () => {
  const DAYS = 24 * HOUR;
  /** As an older version left it: no message says what it shows. */
  async function forget(ids: string[]): Promise<void> {
    await t.host.db.update(messages).set({ letsIn: null }).where(inArray(messages.threadId, ids));
    await t.host.db.update(threads).set({ letsIn: 0 }).where(inArray(threads.id, ids));
  }
  /** The server starts over on the same store. */
  const restart = (): Promise<MailServer> => MailServer.create(t.host, { providers: t.providers, models: t.models });
  const marks = async (id: string): Promise<{ thread: LetsIn; messages: Array<LetsIn | null> }> => ({
    thread: (await t.host.db.select().from(threads).where(eq(threads.id, id)).get())!.letsIn as LetsIn,
    messages: (await t.host.db.select().from(messages).where(eq(messages.threadId, id))).map((row) => row.letsIn as LetsIn | null),
  });

  test("a start looks at the last seven days', the older counts by its category; and each start again at what has no mark", async () => {
    const { inbox } = await t.connect({ address: "me@kept.example", history: [historyFromKnown] });
    const code = await t.receive(inbox, { from: KNOWN, automated: true, subject: "Your sign-in code", text: "It is 482913", date: at(-6 * DAYS) });
    const old = await t.receive(inbox, { from: KNOWN, automated: true, subject: "Your old sign-in code", text: "It is 482913", date: at(-8 * DAYS) });
    const plain = await t.receive(inbox, { from: KNOWN, subject: "Lunch?", text: "Shall we?", date: at(-HOUR) });
    const own = await t.receive(inbox, { from: { email: "me@kept.example" }, to: [KNOWN], outgoing: true, subject: "Your sign-in code is 482913", text: "482913", date: at(-HOUR) });
    await forget([code.id, old.id, plain.id, own.id]);
    const before = (await t.server.thread(t.person, code.id)).thread;
    assert.equal(before.keptFromAgents, undefined);

    const next = await restart();
    assert.deepEqual(await marks(code.id), { thread: says, messages: [says] });
    assert.deepEqual(await marks(old.id), { thread: nothing, messages: [null] });
    assert.deepEqual(await marks(plain.id), { thread: nothing, messages: [nothing] });
    assert.deepEqual(await marks(own.id), { thread: nothing, messages: [nothing] });
    const after = (await next.thread(t.person, code.id)).thread;
    assert.equal(after.keptFromAgents, true);
    // The apps' copies hear of it by its version; a thread that shows nothing stays as it was.
    assert.equal(after.version, before.version + 1);

    // An older version ran on this store in between, and stored one more; what shows less lowers nothing.
    await forget([plain.id]);
    await t.host.db.update(messages).set({ letsIn: null, subject: "Acme", text: "Your code is 482913" }).where(eq(messages.threadId, code.id));
    const third = await restart();
    assert.deepEqual(await marks(plain.id), { thread: nothing, messages: [nothing] });
    assert.deepEqual(await marks(code.id), { thread: says, messages: [may] });
    assert.equal((await third.thread(t.person, code.id)).thread.version, after.version);
  });

  test("what an older version's agent had filed it had not been kept from, so its word settles nothing there", async () => {
    const { inbox } = await t.connect({ address: "me@kept.example", history: [historyFromKnown] });
    const filed = async (subject: string, categorizedBy: "agent" | "person") => {
      const { id } = await t.receive(inbox, { from: KNOWN, automated: true, subject, text: "Your code is 482913" });
      await t.host.db.update(threads).set({ category: "notification", categorizedBy }).where(eq(threads.id, id));
      return id;
    };
    const [byAgent, byPerson] = [await filed("Acme", "agent"), await filed("Lumen", "person")];
    await forget([byAgent, byPerson]);
    const next = await restart();
    assert.equal((await next.thread(t.person, byAgent)).thread.keptFromAgents, true);
    assert.equal((await next.thread(t.person, byPerson)).thread.keptFromAgents, undefined);
  });

  test("in several rounds when there is much of it, the most of a thread's messages counting for it", async () => {
    const { inbox, mailbox } = await t.connect({ address: "me@kept.example", history: [historyFromKnown] });
    for (let n = 0; n < 45; n++) {
      // The first thread may hold a code; the second says so in a newer mail than one that only may.
      mailbox.deliver({
        from: KNOWN,
        automated: true,
        subject: n === 1 ? "Your sign-in code" : "Acme",
        text: [1, 3, 4].includes(n) ? "Your code is 482913" : "Nothing",
        threadKey: `t${n % 3}`,
        date: at(-n * HOUR),
      });
    }
    await t.sync(inbox);
    const rows = await t.host.db.select({ id: threads.id, key: threads.threadKey }).from(threads).where(inArray(threads.threadKey, ["t0", "t1", "t2"]));
    await forget(rows.map((row) => row.id));
    await restart();
    for (const row of rows) {
      const found = await marks(row.id);
      assert.equal(found.messages.length, 15);
      assert.ok(found.messages.every((mark) => mark !== null));
      assert.equal(found.thread, { t0: may, t1: says }[row.key!] ?? nothing);
    }
  });
});
