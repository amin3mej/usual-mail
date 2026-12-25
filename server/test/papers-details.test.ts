// What the AI read of a payment stays with a receipt or an invoice when it is archived, refiled and put back, and is read
// of those archived as they come (docs/contract-ai.md, docs/contract-papers.md). Fake models only.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import type { ActionInput, DecidedCategory, Inbox } from "@usualmail/core";
import { eq } from "drizzle-orm";
import { actions, threads } from "../src/db/index.ts";
import { dataItems } from "../src/index.ts";
import { DONE_PAPERS_MS } from "../src/ai/work.ts";
import { historyFromKnown, makeServer, type TestServer } from "./helpers.ts";

const SHOP = { name: "Hosting", email: "billing@hosting.example" };
const DAY = 24 * 3600_000;
let t: TestServer;
let inbox: Inbox;

beforeEach(async () => {
  t = await makeServer();
  ({ inbox } = await t.connect({ address: "me@studio.example", history: [historyFromKnown, { ...historyFromKnown, from: SHOP, subject: "Welcome" }] }));
  await t.aiOn();
  t.models.choose = (request) => String(dataItems(request.data)[0]?.subject).startsWith("Alert") ? "notification" : "receipt";
  t.models.extract = (request) => String(dataItems(request.data)[0]?.subject).startsWith("Alert")
    ? { summary: "A backup ran", status: "Done", when: null, about: "Backup", amount: null, currency: null, reference: null }
    : { party: "Hosting", amount: "10.00", currency: "EUR", refund: false, state: "paid", dueDate: null, what: "Your plan" };
});
afterEach(() => t.close());

const deliver = (subject: string, at?: number) =>
  t.receive(inbox, { from: SHOP, subject, text: "Paid 10.00 EUR.", automated: true, ...(at && { date: new Date(at).toISOString() }) });
const row = async (subject: string) => (await t.host.db.select().from(threads).where(eq(threads.subject, subject)).get())!;
const act = async (id: string, action: ActionInput) => {
  const { records } = await t.server.act(t.person, { threadIds: [id], action });
  await t.server.whenIdle();
  return records[0]!;
};
const sort = (id: string, category: DecidedCategory) => act(id, { kind: "categorize", category });
const asked = () => t.models.sent("extract").map((sent) => String(dataItems(sent.request.data)[0]?.subject));

describe("a category taken back", () => {
  test("gives an archived receipt what was read of it, without asking again", async () => {
    const { id } = await deliver("Receipt 1");
    const read = (await row("Receipt 1")).payment;
    assert.equal(read?.amount?.minor, 1000);
    await act(id, { kind: "done" });
    t.models.requests.length = 0;
    const moved = await sort(id, "newsletter");
    assert.equal((await row("Receipt 1")).payment, null, "a newsletter has none");
    await t.server.undo(t.person, moved.id);
    await t.server.whenIdle();
    assert.deepEqual((await row("Receipt 1")).payment, read);
    assert.deepEqual(t.models.requests, [], "nothing was asked");
  });

  test("is read again when mail joined meanwhile", async () => {
    const { id } = await t.receive(inbox, { from: SHOP, subject: "Receipt 4", text: "Paid 10.00 EUR.", messageId: "four@hosting.example" });
    const moved = await sort(id, "newsletter");
    await t.tick(60_000);
    t.mailboxes.get(inbox.address)!.deliver({ from: SHOP, subject: "Re: Receipt 4", text: "Paid 10.00 EUR.", inReplyTo: "four@hosting.example" });
    await t.sync(inbox);
    t.models.requests.length = 0;
    await t.server.undo(t.person, moved.id);
    await t.server.whenIdle();
    assert.equal((await row("Receipt 4")).summaryDue, false);
    assert.deepEqual(asked(), ["Receipt 4"]);
  });

  test("gives a notification its event", async () => {
    const { id } = await deliver("Alert 1");
    await t.host.db.update(threads).set({ eventKey: "r1a2b" }).where(eq(threads.id, id));
    const before = await row("Alert 1");
    assert.equal(before.event?.status, "Done");
    await act(id, { kind: "done" });
    const moved = await sort(id, "newsletter");
    assert.equal((await row("Alert 1")).event, null);
    await t.server.undo(t.person, moved.id);
    const after = await row("Alert 1");
    assert.deepEqual([after.event, after.eventKey], [before.event, before.eventKey]);
  });

  test("to another category gives nothing: what was read of a receipt says nothing of an invoice", async () => {
    const { id } = await deliver("Receipt 2");
    await act(id, { kind: "done" });
    t.models.extract = () => null;
    await sort(id, "invoice");
    assert.equal((await row("Receipt 2")).payment?.amount ?? null, null);
  });

  test("is kept in the records of categories only, and goes with the mail", async () => {
    const { id } = await deliver("Receipt 3");
    await act(id, { kind: "done" });
    await sort(id, "newsletter");
    const kept = async () => (await t.host.db.select().from(actions).where(eq(actions.threadId, id)))
      .filter((record) => record.actorKind === "person")
      .map((record) => [record.kind, record.before.threads[0]!.state.details?.payment?.party ?? null, record.before.threads[0]!.after?.details ?? null]);
    assert.deepEqual((await kept()).sort(), [["categorize", "Hosting", (await kept()).find(([kind]) => kind === "categorize")![2]], ["done", null, null]]);
    const mailbox = t.mailboxes.get(inbox.address)!;
    mailbox.remove(mailbox.messages().find((message) => message.subject === "Receipt 3")!.ref);
    await t.sync(inbox);
    assert.equal((await row("Receipt 3"))?.removed ?? true, true);
    assert.ok(!JSON.stringify(await t.host.db.select().from(actions).where(eq(actions.threadId, id))).includes("Hosting"));
  });
});

describe("receipts and invoices a rule files and archives", () => {
  test("are read for what they say of the money, and nothing else is asked", async () => {
    await t.server.createRule(t.person, {
      inboxId: inbox.id, text: "Invoices from Hosting are filed", match: { from: SHOP.email }, then: [{ kind: "categorize", category: "invoice" }, { kind: "done" }],
    });
    t.models.requests.length = 0;
    await deliver("Invoice 1");
    await t.server.whenIdle();
    const filed = await row("Invoice 1");
    assert.deepEqual([filed.category, filed.done, filed.payment?.amount?.minor], ["invoice", true, 1000]);
    assert.deepEqual(t.models.requests.map((sent) => sent.kind), ["extract"]);
    assert.equal((await t.server.aiStatus(t.person)).pending, 0);
  });

  test("not an older one, a trashed one, nor other archived mail", async () => {
    for (const subject of ["Receipt old", "Receipt edge", "Receipt trashed", "Alert done", "Receipt unsorted"]) await deliver(subject);
    const now = t.clock.now();
    const set = (subject: string, values: Partial<typeof threads.$inferInsert>) =>
      t.host.db.update(threads).set({ done: true, payment: null, event: null, summaryDue: true, ...values }).where(eq(threads.subject, subject));
    await set("Receipt old", { lastMessageAt: now - DONE_PAPERS_MS - 1 });
    await set("Receipt edge", { lastMessageAt: now - DONE_PAPERS_MS + DAY });
    await set("Receipt trashed", { trashed: true });
    await set("Alert done", {});
    await set("Receipt unsorted", { category: "unknown", categorizedBy: null, categoryDue: true });
    t.models.requests.length = 0;
    assert.equal((await t.server.aiStatus(t.person)).pending, 1);
    await deliver("Alert 2");
    await t.server.whenIdle();
    assert.deepEqual(asked().filter((subject) => subject !== "Alert 2"), ["Receipt edge"]);
    assert.equal((await row("Receipt unsorted")).category, "unknown", "done mail is never sorted");
  });
});
