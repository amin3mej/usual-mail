// Outlook end to end (docs/contract-sync.md, "Outlook"): the real server and the real Outlook provider against mail's
// fake of Microsoft Graph, driven through REST only. It keeps Gmail's rule of 2026-12-01: the server's own sorting only
// adds and takes away its categories, beside the person's own, and the mail stays in the Inbox; done goes to the
// Archive; what is done in Outlook is read back. Connecting by signing in has its own test (microsoft-sign-in.test.ts).

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { createOutlookProvider } from "@usualmail/mail";
import { FakeGraph } from "@usualmail/mail/testing";
import { subjectOf, turnAiOn } from "./e2e/ai.ts";
import { rawMail } from "./e2e/imap-server.ts";
import { DAY, HOUR, startWorld, type Json, type World } from "./e2e/world.ts";

const ADDRESS = "ana@contoso.example";
const DANA = "Dana Whitfield <dana@lumen.example>";
const SHOP = "Kestrel Roasters <billing@kestrel.example>";
let fake: FakeGraph;
let w: World;
beforeEach(async () => {
  w = await startWorld({ outlook: (credentials, options) => createOutlookProvider(credentials, { ...options, fetch: (url, init) => fake.fetch(url, init) }) });
  // Microsoft's clock is the test's, so an hour that passes here passes there.
  fake = new FakeGraph({ address: ADDRESS, displayName: "Ana Lima", now: () => w.clock.now() });
});
afterEach(async () => {
  await w.close();
  assert.deepEqual(w.errors, [], "nothing went wrong in the background");
});

let next = 0;
const id = (name: string) => `${name.replace(/\W+/g, "-")}-${++next}@outlook-e2e.example`;

const messagesOf = (subject: string) => fake.mailbox.all().filter((m) => m.email.subject === subject);
/** The folder each message with this subject is in, by name, then its categories, sorted. */
const where = (subject: string) => messagesOf(subject).map((m) => [fake.mailbox.folder(m.folder).name, ...[...m.categories].sort()]);

/** What was written to the mailbox since the last look. A batch only asks; its parts are listed on their own. */
const written = () => fake.taken().filter((r) => r.method !== "GET" && r.url !== "/$batch" && !r.url.startsWith("https://login.")).map((r) => `${r.method} ${r.url}`);

/** Connects the inbox, after mail from Dana in it, so the first sync lets Dana in. */
async function connect(): Promise<Json> {
  await fake.deliver(rawMail({ from: DANA, to: ADDRESS, subject: "Earlier", messageId: id("earlier"), date: new Date(w.clock.now()) }), { isRead: true });
  const inbox = await w.ok("POST", "/v1/inboxes", { body: { name: "Contoso", color: "#277A40", provider: "outlook", credentials: fake.credentials, trust: "act_with_undo" } });
  await w.idle();
  return inbox;
}

async function deliver(inbox: Json, from: string, subject: string, extra: Partial<Parameters<typeof rawMail>[0]> = {}): Promise<Json> {
  w.clock.advance(60_000);
  await fake.deliver(rawMail({ from, to: ADDRESS, subject, messageId: id(subject), date: new Date(w.clock.now()), ...extra }));
  await w.sync(inbox.id);
  return w.thread(subject);
}

async function act(threadId: string, action: Json): Promise<Json> {
  const done = await w.ok("POST", "/v1/actions", { body: { threadIds: [threadId], action } });
  await w.idle();
  return done;
}

async function undo(done: Json): Promise<void> {
  await w.ok("POST", `/v1/actions/${done.records[0].id}/undo`);
  await w.idle();
}

const thread = async (threadId: string) => (await w.ok("GET", `/v1/threads/${threadId}`)).thread;
const inHome = async (threadId: string) => (await w.ok("GET", "/v1/home")).items.some((item: Json) => item.id === threadId);

describe("Outlook: what the server writes", () => {
  test("sorting, Screening, a stack and a snooze are categories beside the person's own; the mail stays in the Inbox", async () => {
    const inbox = await connect();
    assert.equal(inbox.address, ADDRESS);
    const mail = await deliver(inbox, DANA, "Plans");
    fake.mailbox.setCategories(messagesOf("Plans")[0]!, ["Red category", "Board"]);
    const own = ["Board", "Red category"];
    for (const [category, label] of [["newsletter", "Newsletters"], ["invoice", "Invoices"], ["receipt", "Receipts"], ["notification", "Updates"], ["otp", "One-Time Codes"]]) {
      await act(mail.id, { kind: "categorize", category });
      assert.deepEqual(where("Plans"), [["Inbox", ...own, `Usual Mail/${label}`]], category);
    }
    await act(mail.id, { kind: "categorize", category: "conversation" });
    assert.deepEqual(where("Plans"), [["Inbox", ...own]]);

    const stranger = await deliver(inbox, "Tomas <tomas@brightfield.example>", "Pricing?");
    assert.deepEqual([stranger.screened, stranger.done], [true, false]);
    assert.deepEqual(where("Pricing?"), [["Inbox", "Usual Mail/Screening"]]);
    await act(stranger.id, { kind: "allow_sender" });
    assert.deepEqual(where("Pricing?"), [["Inbox"]], "let in: the category goes");

    for (const [stack, label] of [["reply_later", "Reply Later"], ["set_aside", "Set Aside"]]) {
      await act(mail.id, { kind: "stack", stack });
      assert.deepEqual(where("Plans"), [["Inbox", ...own, `Usual Mail/${label}`]], stack);
    }
    await act(mail.id, { kind: "unstack" });
    await act(mail.id, { kind: "come_back", at: new Date(w.clock.now() + HOUR).toISOString() });
    assert.deepEqual(where("Plans"), [["Inbox", ...own, "Usual Mail/Snoozed"]]);
    w.clock.advance(2 * HOUR);
    await w.idle();
    assert.deepEqual(where("Plans"), [["Inbox", ...own]], "back: the category goes");
    assert.equal(messagesOf("Plans")[0]!.isRead, false, "still unread");
    // The server's own writes come back with the next sync, and change nothing.
    const before = await thread(mail.id);
    await w.sync(inbox.id);
    assert.deepEqual(await thread(mail.id), before);
  });

  test("done goes to the Archive, undone comes back; read and trash reach Outlook, and are undone there too", async () => {
    const inbox = await connect();
    const mail = await deliver(inbox, DANA, "Weekly digest");
    await act(mail.id, { kind: "categorize", category: "newsletter" });
    const done = await act(mail.id, { kind: "done" });
    assert.deepEqual(where("Weekly digest"), [["Archive", "Usual Mail/Newsletters"]]);
    await undo(done);
    assert.deepEqual(where("Weekly digest"), [["Inbox", "Usual Mail/Newsletters"]]);
    await act(mail.id, { kind: "done" });
    await w.sync(inbox.id);
    assert.equal((await thread(mail.id)).done, true, "its own move read back is no change");
    await act(mail.id, { kind: "not_done" });
    assert.deepEqual(where("Weekly digest"), [["Inbox", "Usual Mail/Newsletters"]]);
    await act(mail.id, { kind: "read" });
    assert.equal(messagesOf("Weekly digest")[0]!.isRead, true);
    const trashed = await act(mail.id, { kind: "trash" });
    assert.equal(where("Weekly digest")[0]![0], "Deleted Items");
    await undo(trashed);
    assert.deepEqual(where("Weekly digest"), [["Inbox", "Usual Mail/Newsletters"]]);
    await w.sync(inbox.id);
    const back = await thread(mail.id);
    assert.deepEqual([back.trashed ?? false, back.done, back.unread, back.category], [false, false, false, "newsletter"]);
  });

  test("the AI's to-do is a category while it is open; checking it archives the mail and takes the category off", async () => {
    const inbox = await connect();
    w.models.choose = (request) => (subjectOf(request.data) === "Pick up your parcel" ? "notification" : "conversation");
    w.models.write = (request) => `About ${subjectOf(request.data)}`;
    w.models.extract = (request) => ({
      summary: subjectOf(request.data), status: null, about: null, date: null, time: null, endTime: null, reference: null, dueTime: null, dueEndTime: null, dueDate: null,
      ...(subjectOf(request.data) === "Pick up your parcel" ? { task: "todo", action: "Pick up parcel" } : { task: null, action: null }),
    });
    await turnAiOn(w, inbox.id);
    const parcel = await deliver(inbox, DANA, "Pick up your parcel", { headers: { "Auto-Submitted": "auto-generated" } });
    await w.idle();
    assert.equal((await thread(parcel.id)).task?.action, "Pick up parcel");
    assert.deepEqual(where("Pick up your parcel"), [["Inbox", "Usual Mail/Tasks", "Usual Mail/Updates"]]);
    await act(parcel.id, { kind: "done" });
    assert.deepEqual(where("Pick up your parcel"), [["Archive", "Usual Mail/Updates"]]);
  });
});

describe("Outlook: what the person does there", () => {
  test("archived there is done here, back in the Inbox is not; read and deleted are read back", async () => {
    const inbox = await connect();
    const mail = await deliver(inbox, DANA, "Order shipped");
    await act(mail.id, { kind: "stack", stack: "set_aside" });
    const [message] = messagesOf("Order shipped");
    fake.mailbox.move(message!, fake.mailbox.known("archive").id);
    await w.sync(inbox.id);
    const archived = await thread(mail.id);
    assert.deepEqual([archived.done, archived.stack ?? null], [true, null]);
    assert.deepEqual(where("Order shipped"), [["Archive"]], "left where the person put it");
    fake.mailbox.move(message!, fake.mailbox.known("inbox").id);
    fake.mailbox.setRead(message!, true);
    await w.sync(inbox.id);
    assert.deepEqual([(await thread(mail.id)).done, (await thread(mail.id)).unread], [false, false]);
    fake.mailbox.move(message!, fake.mailbox.known("deleteditems").id);
    await w.sync(inbox.id);
    assert.equal((await thread(mail.id)).trashed, true);
    assert.equal(await inHome(mail.id), false);
    fake.mailbox.move(message!, fake.mailbox.known("inbox").id);
    await w.sync(inbox.id);
    assert.equal((await thread(mail.id)).trashed ?? false, false, "taken out of Deleted Items");
    assert.equal(await inHome(mail.id), true);
  });

  test("a category of ours the person adds files the mail and is learned from; one they take off is undecided again", async () => {
    const inbox = await connect();
    const mail = await deliver(inbox, DANA, "Field notes");
    const [message] = messagesOf("Field notes");
    fake.mailbox.setCategories(message!, ["Usual Mail/Newsletters", "Board"]);
    await w.sync(inbox.id);
    await w.idle();
    const filed = await thread(mail.id);
    assert.deepEqual([filed.category, filed.categorizedBy, filed.done], ["newsletter", "mailbox", false]);
    assert.deepEqual(where("Field notes"), [["Inbox", "Board", "Usual Mail/Newsletters"]]);
    await act(mail.id, { kind: "come_back", at: new Date(w.clock.now() + DAY).toISOString() });
    assert.deepEqual(where("Field notes"), [["Inbox", "Board", "Usual Mail/Newsletters", "Usual Mail/Snoozed"]]);
    fake.mailbox.setCategories(message!, ["Board", "Usual Mail/Newsletters"]);
    await w.sync(inbox.id);
    assert.equal((await thread(mail.id)).comeBackAt, undefined, "the Snoozed category taken off ends the snooze");
  });

  test("junk isn't shown; once the person says it isn't junk it is new mail like any other", async () => {
    const inbox = await connect();
    await fake.deliver(rawMail({ from: "Win <win@prize.example>", to: ADDRESS, subject: "You won", messageId: id("won"), date: new Date(w.clock.now()) }), { folder: "junkemail" });
    await w.sync(inbox.id);
    const shown = async () => JSON.stringify([await w.ok("GET", "/v1/home"), await w.ok("GET", "/v1/screening"), await w.ok("GET", "/v1/search?q=won")]);
    assert.ok(!(await shown()).includes("You won"));
    fake.mailbox.move(messagesOf("You won")[0]!, fake.mailbox.known("inbox").id);
    await w.sync(inbox.id);
    assert.equal((await w.thread("You won")).screened, true, "a stranger's, screened as any other");
  });
});

describe("Outlook: the person's own mail", () => {
  test("a mail to oneself, which Outlook keeps twice, is one message of the person's own here; neither copy is touched", async () => {
    const inbox = await connect();
    const raw = rawMail({ from: `Ana Lima <${ADDRESS}>`, to: ADDRESS, subject: "Note to self", messageId: id("note"), date: new Date(w.clock.now()) });
    await fake.deliver(raw, { folder: "sentitems", isRead: true, conversationId: "note" });
    await fake.deliver(raw, { conversationId: "note" });
    fake.taken();
    await w.sync(inbox.id);
    const note = await w.thread("Note to self");
    assert.deepEqual([note.messageCount, note.done], [1, true], "nothing to answer: as in Gmail");
    assert.equal((await w.ok("GET", `/v1/threads/${note.id}`)).messages[0].outgoing, true);
    assert.deepEqual(written(), []);
  });

  test("a reply goes out through Outlook, in its conversation, and is the thread's own once Sent Items has it", async () => {
    const inbox = await connect();
    const question = await deliver(inbox, DANA, "Which size?", { date: new Date(w.clock.now() - HOUR) });
    const detail = await w.ok("GET", `/v1/threads/${question.id}`);
    await act(question.id, { kind: "stack", stack: "reply_later" });
    const draft = await w.ok("POST", "/v1/drafts", { body: {
      inboxId: inbox.id, threadId: question.id, inReplyToMessageId: detail.messages[0].id, to: [{ email: "dana@lumen.example", name: "Dana Whitfield" }], subject: "Re: Which size?", body: "The large one, please.",
    } });
    await w.ok("POST", `/v1/drafts/${draft.id}/send`);
    w.clock.advance(60_000);
    await w.idle();
    assert.equal(fake.drafts.sent.length, 1);
    const [sent] = fake.drafts.sent;
    assert.deepEqual([sent!.email.subject, sent!.conversationId], ["Re: Which size?", messagesOf("Which size?")[0]!.conversationId]);
    await w.sync(inbox.id);
    const answered = await w.ok("GET", `/v1/threads/${question.id}`);
    assert.deepEqual(answered.messages.map((m: Json) => [m.outgoing, m.text?.trim()]), [[false, "Body of Which size?"], [true, "The large one, please."]]);
    assert.equal(answered.thread.stack ?? null, null, "answered: off the pile");
    assert.deepEqual((await w.ok("GET", "/v1/drafts")).items ?? [], []);
    assert.deepEqual(where("Re: Which size?"), [["Sent Items"]]);
  });
});

describe("Outlook: older mail in the mailbox", () => {
  test("found there in Outlook's own search language, opened as the mailbox has it, and nothing is written for it", async () => {
    const old = async (from: string, subject: string, daysAgo: number, folder: string, body: string) => {
      const at = w.clock.now() - daysAgo * DAY;
      await fake.deliver(rawMail({ from, to: ADDRESS, subject, messageId: id("old"), date: new Date(at), body }), { folder, isRead: true, received: at, created: at });
    };
    await old(SHOP, "Receipt for your beans", 90, "archive", "Kestrel coffee beans, 18.60 EUR, paid.");
    await old(DANA, "Question about the lease", 60, "inbox", "Could you look at the lease before Friday?");
    await old("Spammy <win@junk.example>", "Kestrel prize", 70, "junkemail", "Kestrel prize");
    const inbox = await connect();
    assert.deepEqual((await w.ok("GET", "/v1/search?q=beans")).items, [], "older than the first sync's window");
    const answer = await w.ok("GET", "/v1/search/remote?q=kestrel");
    assert.deepEqual(answer.inboxes, [{ inboxId: inbox.id, state: "ok" }]);
    assert.deepEqual(answer.items.map((hit: Json) => [hit.subject, hit.archived, hit.messageCount]), [["Receipt for your beans", true, 1]], "without the junk");
    assert.ok(fake.requests.some((r) => /\$search="/.test(r.url)), "in Outlook's own words");
    fake.taken();
    const opened = await w.ok("POST", `/v1/search/remote/${answer.items[0].id}/open`);
    assert.deepEqual([opened.thread.subject, opened.thread.done, opened.thread.screened], ["Receipt for your beans", true, false]);
    assert.deepEqual(opened.messages.map((m: Json) => m.text?.trim()), ["Kestrel coffee beans, 18.60 EUR, paid."]);
    await w.idle();
    const [lease] = (await w.ok("GET", "/v1/search/remote?q=lease")).items;
    assert.equal(lease.archived, false);
    const question = await w.ok("POST", `/v1/search/remote/${lease.id}/open`);
    assert.equal(question.thread.done, false, "still in the Inbox there");
    await w.sync(inbox.id);
    assert.deepEqual(written(), []);
  });

  test("a sign-in Microsoft no longer accepts says so in the search and in the inbox's status", async () => {
    const inbox = await connect();
    fake.tokens.refusal = { error: "invalid_grant", number: 700082 };
    fake.tokens.revokeAccess();
    const answer = await w.ok("GET", "/v1/search/remote?q=beans");
    assert.equal(answer.inboxes[0].state, "needs_sign_in");
    await w.call("POST", `/v1/inboxes/${inbox.id}/sync`);
    await w.idle();
    const [now] = await w.ok("GET", "/v1/inboxes");
    assert.deepEqual([now.status, now.statusReason], ["needs_attention", "needs_sign_in"], JSON.stringify(now));
    for (const line of w.errors) assert.match(line, /^Syncing inb_\S+ failed/);
    w.errors.length = 0;
  });
});
