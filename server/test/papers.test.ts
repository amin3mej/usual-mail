// An inbox's receipts and invoices of some time (docs/contract-papers.md): which of its mails are listed, what each says
// of the money, its files, and what may be missing. What the AI would have read is written to the store.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { ServiceError, type Inbox, type Paper, type PapersQuery, type PaymentDetails } from "@usualmail/core";
import { eq } from "drizzle-orm";
import { threads } from "../src/db/index.ts";
import { createApp } from "../src/rest/app.ts";
import { remoteId } from "../src/search/remote.ts";
import type { DeliverInput, MemoryMailbox } from "../src/testing/index.ts";
import { KNOWN, makeServer, type TestServer } from "./helpers.ts";

const SHOP = { name: "Paperloop Billing", email: "billing@paperloop.example" };
const NOVEMBER = { after: "2026-11-01T00:00:00Z", before: "2026-12-01T00:00:00Z" };
const OCTOBER = { after: "2026-10-01T00:00:00Z", before: NOVEMBER.after };
const PAID: PaymentDetails = { party: "Paperloop", amount: { minor: 4900, currency: "EUR" }, refund: false, state: "paid", dueDate: null, what: "Your plan" };
const DUE: PaymentDetails = { ...PAID, state: "due", dueDate: "2026-11-30", what: "Two crates" };
/** What a mail that doesn't say the amount has. */
const PARTY_ALONE: PaymentDetails = { party: "Paperloop", amount: null, refund: false, state: null, dueDate: null, what: null };

let t: TestServer;
let inbox: Inbox;
let mailbox: MemoryMailbox;
let made = 0;

const pdf = (filename: string, more: Partial<NonNullable<DeliverInput["attachments"]>[number]> = {}) =>
  ({ id: `att-${++made}`, filename, mimeType: "application/pdf", size: 1200, inline: false, ...more });
/** A mail from the shop on a day of November (or of another month, by a whole date). */
const mail = (day: number | string, subject: string, more: Partial<DeliverInput> = {}): DeliverInput =>
  ({ from: SHOP, subject, text: "Thank you.", date: typeof day === "string" ? day : `2026-11-${String(day).padStart(2, "0")}T10:00:00Z`, ...more });

async function connect(history: DeliverInput[], address = "me@acme.example") {
  ({ inbox, mailbox } = await t.connect({ address, agentAccess: true, history }));
}

/** Files a thread as the AI would have, with what it read of the money. */
const file = (subject: string, category: "receipt" | "invoice", payment: PaymentDetails | null = null) =>
  t.host.db.update(threads).set({ category, payment }).where(eq(threads.subject, subject));

const papers = (query: Partial<PapersQuery> = {}) => t.server.papers(t.person, { inboxId: inbox.id, ...NOVEMBER, ...query });
const listed = async (query: Partial<PapersQuery> = {}) => (await papers(query)).items;
/** What each paper is told by: its subject, its files and the money. */
const told = (items: Paper[]) => items.map((paper) => [paper.subject, paper.files.map(({ filename }) => filename), paper.payment]);
const refused = (work: Promise<unknown>, code: string) => assert.rejects(work, (error) => error instanceof ServiceError && error.code === code);

beforeEach(async () => (t = await makeServer()));
afterEach(async () => t.close());

describe("which mails are listed", () => {
  test("each receipt and invoice with its date, sender, files and what was read; without a file, the mail itself", async () => {
    await connect([
      mail(3, "Your receipt", { attachments: [pdf("Receipt-1.pdf"), pdf("Terms.pdf")] }),
      mail(9, "An invoice in the mail", { from: { email: "till@kestrel.example" } }),
      mail(10, "News", { attachments: [pdf("News.pdf")] }),
    ]);
    await file("Your receipt", "receipt", PAID);
    await file("An invoice in the mail", "invoice");
    const { items, missing, nextCursor } = await papers();
    const [invoice, receipt] = [await t.threadBySubject("An invoice in the mail"), await t.threadBySubject("Your receipt")];
    const messages = (await t.server.thread(t.person, receipt.id)).messages;
    assert.deepEqual(items, [
      {
        messageId: (await t.server.thread(t.person, invoice.id)).messages[0]!.id,
        threadId: invoice.id,
        inboxId: inbox.id,
        date: "2026-11-09T10:00:00Z",
        from: { email: "till@kestrel.example" },
        subject: "An invoice in the mail",
        category: "invoice",
        files: [],
      },
      {
        messageId: messages[0]!.id,
        threadId: receipt.id,
        inboxId: inbox.id,
        date: "2026-11-03T10:00:00Z",
        from: SHOP,
        subject: "Your receipt",
        category: "receipt",
        payment: PAID,
        files: messages[0]!.attachments,
      },
    ]);
    assert.deepEqual(messages[0]!.attachments.map(({ filename }) => filename), ["Receipt-1.pdf", "Terms.pdf"]);
    assert.deepEqual([missing, nextCursor], [{ screened: 0, unsorted: 1, heldSince: "2026-11-03T10:00:00Z" }, undefined]);
  });

  test("from the first moment on and before the last, in whatever time zone they are given", async () => {
    const subjects = ["Just before", "At the first moment", "Just after"];
    await connect(["2026-10-31T22:59:59Z", "2026-10-31T23:00:00Z", "2026-10-31T23:00:01Z"].map((date, i) => mail(date, subjects[i]!)));
    for (const subject of subjects) await file(subject, "receipt");
    const from = "2026-11-01T00:00:00+01:00";
    assert.deepEqual((await listed({ after: from })).map(({ subject }) => subject), ["Just after", "At the first moment"]);
    assert.deepEqual((await listed({ after: OCTOBER.after, before: from })).map(({ subject }) => subject), ["Just before"]);
  });

  test("done ones too; not trashed ones, another inbox's, nor ones from a sender nobody has let in, which are counted", async () => {
    await connect([mail(3, "Elsewhere")], "second@acme.example");
    const elsewhere = inbox;
    const sent = { from: { email: "me@acme.example" }, to: [KNOWN], outgoing: true };
    await connect([mail(2, "Done"), mail(3, "Trashed"), mail(4, "Unsorted"), mail(5, "Unsorted too"), mail(6, "What they sent", sent)]);
    await t.host.db.update(threads).set({ category: "unknown" }).where(eq(threads.subject, "What they sent"));
    for (const subject of ["Elsewhere", "Done", "Trashed"]) await file(subject, "receipt");
    await t.server.act(t.person, { threadIds: [(await t.threadBySubject("Done")).id], action: { kind: "done" } });
    await t.server.act(t.person, { threadIds: [(await t.threadBySubject("Trashed")).id], action: { kind: "trash" } });
    for (const name of ["one", "two", "three"]) {
      const waiting = await t.receive(inbox, mail(15, `From stranger ${name}`, { from: { email: `${name}@strangers.example` } }));
      assert.equal(waiting.screened, true);
      if (name !== "three") await file(waiting.subject, "invoice");
    }
    const { items, missing } = await papers();
    assert.deepEqual(items.map(({ subject }) => subject), ["Done"]);
    assert.deepEqual(missing, { screened: 2, unsorted: 2, heldSince: "2026-11-02T10:00:00Z" });
    assert.deepEqual((await papers({ inboxId: elsewhere.id })).items.map(({ subject }) => subject), ["Elsewhere"]);
  });

  test("a picture in the text, a signature and a calendar entry aren't files of it, nor what the inbox itself sent", async () => {
    await connect([
      mail(3, "Booked", {
        threadKey: "a",
        text: "You paid €49.00.",
        attachments: [
          pdf("logo.png", { mimeType: "image/png", inline: true }), pdf("smime.p7s", { mimeType: "application/PKCS7-signature" }), pdf("invite.ics", { mimeType: "text/calendar" }),
        ],
      }),
      mail(4, "Re: Booked", { threadKey: "a", from: { email: "me@acme.example" }, to: [SHOP], outgoing: true, attachments: [pdf("Passport.pdf")] }),
      mail(5, "Scanned", { attachments: [pdf("scan.jpg", { mimeType: "image/jpeg" })] }),
    ]);
    for (const subject of ["Booked", "Scanned"]) await file(subject, "receipt", PAID);
    assert.deepEqual(told(await listed()), [["Scanned", ["scan.jpg"], PAID], ["Booked", [], PAID]]);
  });

  test("a mail from a sender they blocked isn't listed in a conversation somebody else began", async () => {
    await connect([
      mail(3, "The boat", { threadKey: "boat", from: KNOWN, attachments: [pdf("Boat.pdf")] }),
      mail(4, "Re: The boat", { threadKey: "boat", attachments: [pdf("Offer.pdf")] }),
      mail(5, "An offer"),
    ]);
    await file("The boat", "invoice");
    assert.deepEqual((await listed()).map(({ files }) => files[0]!.filename), ["Boat.pdf", "Offer.pdf"]);
    await t.server.act(t.person, { threadIds: [(await t.threadBySubject("An offer")).id], action: { kind: "block_sender" } });
    assert.deepEqual((await listed()).map(({ files }) => files[0]!.filename), ["Boat.pdf"]);
  });
});

describe("a thread of several mails", () => {
  /** One thread of these mails, filed as an invoice with what was read. */
  async function thread(payment: PaymentDetails | null, mails: Array<[day: number | string, subject: string, more?: Partial<DeliverInput>]>) {
    await connect(mails.map(([day, subject, more]) => mail(day, subject, { threadKey: "one", ...more })));
    await file(mails[0]![1], "invoice", payment);
  }

  test("each that brought a file; the one that says the amount has what was read, the others the party", async () => {
    await thread(DUE, [
      [3, "Your invoice", { text: "Please pay €49.00 by 30 November 2026.", attachments: [pdf("Invoice.pdf")] }],
      [5, "Re: Your invoice", { text: "Any questions?" }],
      [7, "Our terms", { text: "As promised.", attachments: [pdf("Terms.pdf")] }],
    ]);
    assert.deepEqual(told(await listed()), [["Your invoice", ["Invoice.pdf"], DUE], ["Our terms", ["Terms.pdf"], PARTY_ALONE]]);
  });

  test("the newest that says the amount too, when no file came with it", async () => {
    await thread(PAID, [
      [3, "Your order", { text: "Total: 49.00 EUR" }],
      [4, "Your order is paid", { html: "<p>We received <b>&euro;49</b>.</p>", text: "" }],
      [5, "Your papers", { text: "See the file.", attachments: [pdf("Invoice.pdf")] }],
    ]);
    assert.deepEqual(told(await listed()), [["Your order is paid", [], PAID], ["Your papers", ["Invoice.pdf"], PARTY_ALONE]]);
  });

  test("a reminder of it, or word that it is paid, is no paper beside the invoice, which has what it says", async () => {
    await thread(DUE, [
      [3, "Your invoice", { text: "Please pay €49.00.", attachments: [pdf("Invoice.pdf")] }],
      [9, "Reminder", { text: "€49.00 is due on 30 November 2026." }],
    ]);
    assert.deepEqual(told(await listed()), [["Your invoice", ["Invoice.pdf"], DUE]]);
  });

  test("an earlier one that says the same amount has it, but not how it stands now", async () => {
    const mails: Parameters<typeof thread>[1] = [
      [3, "Your invoice", { text: "Please pay €49.00.", attachments: [pdf("Invoice.pdf")] }],
      [5, "€49.00 received", { attachments: [pdf("Receipt.pdf")] }],
    ];
    await thread(PAID, mails);
    assert.deepEqual((await listed()).map(({ payment }) => payment), [{ ...PARTY_ALONE, amount: PAID.amount }, PAID]);
    // Money that came back was paid once: the first mail isn't about the refund.
    await file("Your invoice", "receipt", { ...PAID, refund: true });
    assert.deepEqual((await listed()).map(({ payment }) => payment), [PARTY_ALONE, { ...PAID, refund: true }]);
  });

  test("over the end of a month, each month has its own mails and what those say", async () => {
    await thread(PAID, [
      ["2026-10-28T10:00:00Z", "Your invoice", { text: "Please pay 49,00 €.", attachments: [pdf("October.pdf")] }],
      [NOVEMBER.after, "Next one", { text: "Please pay 49,00 €.", attachments: [pdf("November.pdf")] }],
      [5, "Re: Next one", { text: "Thanks for paying!" }],
    ]);
    assert.deepEqual(told(await listed(OCTOBER)), [["Your invoice", ["October.pdf"], { ...PARTY_ALONE, amount: PAID.amount }]]);
    assert.deepEqual(told(await listed()), [["Next one", ["November.pdf"], PAID]]);
    // The amount a later one replaced isn't kept.
    await file("Your invoice", "invoice", { ...DUE, amount: { minor: 5200, currency: "EUR" } });
    assert.deepEqual(told(await listed(OCTOBER)), [["Your invoice", ["October.pdf"], PARTY_ALONE]]);
  });

  test("over the end of a month without files, each month has the last that says the amount", async () => {
    await thread(PAID, [
      ["2026-10-27T10:00:00Z", "Soon", { text: "We will ask for €49.00." }],
      ["2026-10-28T10:00:00Z", "Your invoice", { text: "Please pay €49.00." }],
      [3, "Next one", { text: "Please pay €49.00." }],
    ]);
    assert.deepEqual(told(await listed(OCTOBER)), [["Your invoice", [], { ...PARTY_ALONE, amount: PAID.amount }]]);
    assert.deepEqual(told(await listed()), [["Next one", [], PAID]]);
  });

  test("what follows it in the next month is no paper of that one", async () => {
    await thread(PAID, [
      ["2026-10-28T10:00:00Z", "Your receipt", { text: "You paid €49.00." }],
      [3, "Re: Your receipt", { text: "How was it?" }],
    ]);
    assert.deepEqual(told(await listed(OCTOBER)), [["Your receipt", [], PAID]]);
    assert.deepEqual(await listed(), []);
  });

  test("with no amount read, the last file's mail has the rest; with neither, the thread's newest mail", async () => {
    const read = { ...DUE, amount: null };
    await thread(read, [
      ["2026-10-28T10:00:00Z", "The first", { attachments: [pdf("First.pdf")] }],
      [3, "The second", { attachments: [pdf("Second.pdf")] }],
      [5, "Any questions?"],
    ]);
    assert.deepEqual(told(await listed(OCTOBER)), [["The first", ["First.pdf"], PARTY_ALONE]]);
    assert.deepEqual(told(await listed()), [["The second", ["Second.pdf"], read]]);
    await connect([mail("2026-10-28T10:00:00Z", "Only words", { threadKey: "words" }), mail(3, "More words", { threadKey: "words" })], "second@acme.example");
    await file("Only words", "invoice", read);
    assert.deepEqual(await listed(OCTOBER), []);
    assert.deepEqual(told(await listed()), [["More words", [], read]]);
  });

  test("wholly in the month but saying its amount nowhere, its newest mail with the party alone", async () => {
    await thread(PAID, [[3, "Your order"], [4, "It is on its way"]]);
    assert.deepEqual(told(await listed()), [["It is on its way", [], PARTY_ALONE]]);
    // Only they themselves said it.
    await connect([
      mail(3, "My invoice", { threadKey: "mine", from: { email: "own@acme.example" }, to: [KNOWN], outgoing: true, text: "€49.00, please." }),
      mail(4, "Re: My invoice", { threadKey: "mine", from: KNOWN, text: "Done." }),
    ], "own@acme.example");
    await file("My invoice", "invoice", PAID);
    assert.deepEqual(told(await listed()), [["Re: My invoice", [], PARTY_ALONE]]);
  });

  test("an amount of zero that an older version kept is none", async () => {
    await thread({ ...PAID, amount: { minor: 0, currency: "EUR" } }, [[3, "Free of charge", { text: "Total €0.00" }]]);
    assert.deepEqual(told(await listed()), [["Free of charge", [], { ...PAID, amount: null }]]);
  });
});

describe("what may be missing", () => {
  test("the oldest mail the server took says since when it has any; one opened from a search of the mailbox doesn't", async () => {
    const old = Array.from({ length: 25 }, (_, i) => mail(`2025-06-${String(i + 1).padStart(2, "0")}T10:00:00Z`, `Old ${i}`, { threadKey: `old-${i}` }));
    ({ inbox, mailbox } = await t.connect({ address: "me@acme.example", mailbox: { kind: "gmail" }, history: [...old, mail("2026-10-20T10:00:00Z", "The first held"), mail(3, "Recent")] }));
    for (const { threadKey } of old) {
      // As slowly as a person may.
      await t.tick(10_000);
      await t.server.openRemote(t.person, remoteId(inbox.id, threadKey!));
    }
    await file("Old 4", "receipt", PAID);
    const { items, missing } = await papers({ after: "2025-06-01T00:00:00Z", before: "2025-07-01T00:00:00Z" });
    assert.deepEqual(items.map(({ subject }) => subject), ["Old 4"], "what was opened is here, and counts");
    assert.equal(missing!.heldSince, "2026-10-20T10:00:00Z");
    assert.equal(missing!.unsorted, 24);
  });

  test("an inbox without any mail has none, and says so", async () => {
    await connect([]);
    assert.deepEqual(await papers(), { items: [], missing: { screened: 0, unsorted: 0, heldSince: null } });
  });
});

describe("asking for them", () => {
  test("a page at a time, by threads, newest first; what is missing with the first", async () => {
    await connect(Array.from({ length: 5 }, (_, i) => mail(i + 2, `Receipt ${i}`, { date: "2026-11-05T10:00:00Z" })));
    for (let i = 0; i < 5; i++) await file(`Receipt ${i}`, "receipt", PAID);
    const pages = [await papers({ limit: 2 })];
    while (pages.at(-1)!.nextCursor) pages.push(await papers({ limit: 2, cursor: pages.at(-1)!.nextCursor! }));
    assert.deepEqual(pages.map(({ items, missing }) => [items.length, Boolean(missing)]), [[2, true], [2, false], [1, false]]);
    assert.equal(new Set(pages.flatMap(({ items }) => items.map(({ messageId }) => messageId))).size, 5);
  });

  test("150 threads of files at once", async () => {
    await connect(Array.from({ length: 150 }, (_, i) => mail(3, `Receipt ${i}`, { attachments: [pdf(`${i}.pdf`)] })));
    await t.host.db.update(threads).set({ category: "receipt", payment: PAID });
    const items = await listed({ limit: 200 });
    assert.equal(items.length, 150);
    assert.ok(items.every(({ files, payment }) => files.length === 1 && payment?.amount?.minor === 4900));
  });

  test("is a person's: an agent is told so, even for an inbox it may read", async () => {
    await connect([mail(3, "Your receipt")]);
    await refused(t.server.papers((await t.agent([inbox.id])).caller, { inboxId: inbox.id, ...NOVEMBER }), "needs_person");
  });

  test("refuses an inbox that isn't there and a time that is none", async () => {
    await connect([]);
    await refused(papers({ inboxId: "inb_nobody" }), "not_found");
    await refused(papers({ after: NOVEMBER.before }), "invalid");
    await refused(papers({ after: "2026-12-02T00:00:00Z" }), "invalid");
    await refused(papers({ before: "November" }), "invalid");
    await refused(papers({ limit: 0 }), "invalid");
    await refused(papers({ month: "2026-11" } as Partial<PapersQuery>), "invalid");
  });

  test("over the web", async () => {
    await connect([mail(3, "Your receipt", { attachments: [pdf("Receipt.pdf")] })]);
    await file("Your receipt", "receipt", PAID);
    const app = createApp(t.server, { log: t.host.log, scheduler: t.clock });
    const get = (query: Record<string, string>) => app.request(`/v1/papers?${new URLSearchParams(query)}`, { headers: { authorization: `Bearer ${t.personToken}` } });
    const answer = await get({ inboxId: inbox.id, ...NOVEMBER });
    assert.equal(answer.status, 200);
    assert.deepEqual(await answer.json(), JSON.parse(JSON.stringify(await papers())));
    assert.equal((await get({ inboxId: inbox.id, after: NOVEMBER.after })).status, 400);
    assert.equal((await app.request(`/v1/papers?${new URLSearchParams({ inboxId: inbox.id, ...NOVEMBER })}`)).status, 401);
  });
});
