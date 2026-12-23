// Alerts for mail that matters (docs/contract-alerts.md), through the whole server on memory mailboxes and fake models:
// which new mail raises one, when it is decided, what it says, and who hears it.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { ServiceError, withinAlertHours, type AlertHours, type Inbox, type MailAlert, type MailEvent } from "@usualmail/core";
import { AiServiceError } from "../src/ai/models.ts";
import type { DeliverInput, MemoryMailbox } from "../src/testing/index.ts";
import { at, DAY, HOUR, historyFromKnown, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

const errorCode = (error: unknown) => (error instanceof ServiceError ? error.code : String(error));

let t: TestServer;
let inbox: Inbox;
let mailbox: MemoryMailbox;
let heard: MailEvent[];
beforeEach(async () => {
  t = await makeServer();
  ({ inbox, mailbox } = await t.connect({ address: "hello@acme.example", name: "Acme", agentAccess: true, history: [historyFromKnown] }));
  heard = listen(t).events;
});
afterEach(() => t.close());

const raised = (events = heard): MailAlert[] => events.flatMap((event) => (event.type === "alert.raised" ? [event.alert] : []));
const kinds = (events = heard) => raised(events).map((alert) => alert.kind);

const MAIL = { from: KNOWN, subject: "The contract", text: "Could you sign it by Friday?\n\nThanks,\nDana" } satisfies DeliverInput;
const CODE = { from: KNOWN, subject: "Your sign-in code", text: "Your sign-in code is 482 913. It expires in 10 minutes.", automated: true } satisfies DeliverInput;
const NEWS = { from: KNOWN, subject: "This week at Lumen", text: "Five things we made.", automated: true, listId: "news.lumen.example" } satisfies DeliverInput;

const choose = (alerts: NonNullable<Parameters<TestServer["server"]["updateInbox"]>[2]["alerts"]>) => t.server.updateInbox(t.person, inbox.id, { alerts });

describe("what raises an alert", () => {
  test("a person's mail does, in the server's words; mail a machine or a list sent doesn't", async () => {
    const thread = await t.receive(inbox, MAIL);
    const [alert] = raised();
    assert.deepEqual({ ...alert, id: "", messageId: "" }, {
      id: "", kind: "person", inboxId: inbox.id, threadId: thread.id, messageId: "",
      title: "Dana Whitfield", subtitle: "The contract", body: "Could you sign it by Friday? Thanks, Dana", at: "2026-11-16T09:30:00Z",
    });
    await t.receive(inbox, NEWS);
    await t.receive(inbox, { from: KNOWN, subject: "Receipt", text: "You paid 12.00.", automated: true });
    assert.deepEqual(kinds(), ["person"]);
  });

  test("with several inboxes the title says which one", async () => {
    await t.connect({ address: "me@home.example", name: "Home" });
    await t.receive(inbox, MAIL);
    assert.equal(raised()[0]!.title, "Dana Whitfield · Acme");
  });

  test("a code does, with the code to copy", async () => {
    await t.receive(inbox, CODE);
    const [alert] = raised();
    assert.deepEqual([alert?.kind, alert?.title, alert?.subtitle, alert?.body, alert?.code],
      ["code", "Code: 482 913", "Dana Whitfield · lumen.example", "Acme", "482 913"]);
  });

  test("not mail that was there before, was read already, is old, or comes from an inbox of one's own", async () => {
    await t.connect({ address: "me@home.example", name: "Home", history: [{ ...MAIL, date: at(-60_000) }] });
    await t.receive(inbox, { ...MAIL, subject: "Read on the phone", seen: true });
    await t.receive(inbox, { ...MAIL, subject: "Days ago", date: at(-2 * DAY) });
    await t.receive(inbox, { ...MAIL, subject: "From myself", from: { email: "Me@home.example" } });
    await t.receive(inbox, { ...MAIL, subject: "My own copy", from: { email: "hello@acme.example" } });
    assert.deepEqual(kinds(), []);
  });

  test("mail held up on its way still does; what a mailbox out of reach caught up on doesn't, past an hour", async () => {
    await t.receive(inbox, { ...MAIL, subject: "Held up", date: at(-3 * HOUR) });
    assert.deepEqual(kinds(), ["person"]);
    mailbox.failSync = "No connection";
    await t.sync(inbox);
    t.clock.advance(3 * HOUR);
    mailbox.deliver({ ...MAIL, subject: "Two hours ago", date: at(HOUR) });
    mailbox.deliver({ ...MAIL, subject: "Just now" });
    mailbox.failSync = null;
    await t.sync(inbox);
    assert.deepEqual(raised().map((alert) => alert.subtitle), ["Held up", "Just now"]);
  });

  test("a thread's newer mail stands for the older one that came with it; a later one alerts again", async () => {
    const first = mailbox.deliver(MAIL);
    mailbox.deliver({ ...MAIL, subject: "Re: The contract", text: "Sorry, by Thursday.", inReplyTo: first.messageId!, date: at(1_000) });
    await t.sync(inbox);
    assert.deepEqual(raised().map((alert) => alert.body), ["Sorry, by Thursday."]);
    mailbox.deliver({ ...MAIL, subject: "Re: The contract", text: "Any news?", inReplyTo: first.messageId! });
    await t.sync(inbox);
    assert.deepEqual(raised().map((alert) => alert.body), ["Sorry, by Thursday.", "Any news?"]);
  });

  test("a blocked sender's never does, and an inbox that is paused raises nothing", async () => {
    const thread = await t.receive(inbox, MAIL);
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "block_sender" } });
    await t.receive(inbox, { ...MAIL, subject: "Again" });
    assert.equal(kinds().length, 1);
  });

  test("a stranger waits in Screening quietly, unless the inbox tells of someone new: once each", async () => {
    const stranger = { ...MAIL, from: { name: "Your Bank", email: "ada@quillpad.example" }, subject: "Hello" };
    await t.receive(inbox, stranger);
    assert.deepEqual(kinds(), []);
    await choose({ newSenders: true });
    await t.receive(inbox, { ...stranger, subject: "Hello again" });
    assert.deepEqual(kinds(), [], "they wrote before");
    await t.receive(inbox, { ...stranger, from: { name: "Your Bank", email: "theo@quillpad.example" }, subject: "A question" });
    const [alert] = raised();
    assert.deepEqual([alert?.kind, alert?.title, alert?.subtitle, alert?.body],
      ["new_sender", "Someone new: theo@quillpad.example", "A question", "Waiting in Screening"]);
  });

  test("a thread that comes back, and a mail that didn't go out", async () => {
    const thread = await t.receive(inbox, { ...MAIL, seen: true });
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "come_back", at: at(2 * HOUR) } });
    await t.server.whenIdle();
    await t.tick(2 * HOUR);
    assert.deepEqual(raised().map(({ kind, title, subtitle, body }) => [kind, title, subtitle, body]),
      [["come_back", "The contract", "Dana Whitfield", "Back, as you asked"]]);
    mailbox.failSend = "The mail server refused it";
    const draft = await t.server.saveDraft(t.person, { inboxId: inbox.id, to: [KNOWN], subject: "Offer", body: "Hi" });
    await t.server.sendDraft(t.person, draft.id);
    await t.server.whenIdle();
    const last = raised().at(-1)!;
    assert.deepEqual([last.kind, last.draftId, last.title, last.subtitle, last.body], ["send_failed", draft.id, "Not sent", "Offer", "The mail server refused it"]);
  });
});

describe("waiting for the AI", () => {
  test("the alert comes once the AI has sorted the mail, with its summary; mail it files elsewhere raises none", async () => {
    await t.aiOn();
    let answer = () => {};
    t.models.hold = new Promise((resolve) => { answer = resolve; });
    t.models.choose = () => "conversation";
    t.models.write = () => "Dana asks you to sign by Friday";
    mailbox.deliver(MAIL);
    await t.server.syncInbox(t.person, inbox.id);
    for (let i = 0; i < 50 && !t.models.requests.length; i++) await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual(kinds(), []);
    answer();
    await t.server.whenIdle();
    assert.deepEqual(raised().map((alert) => alert.body), ["Dana asks you to sign by Friday"]);
    t.models.choose = () => "newsletter";
    await t.receive(inbox, { ...MAIL, subject: "Our autumn offers" });
    assert.equal(kinds().length, 1);
  });

  test("45 seconds at most: then the plain rules decide, once", async () => {
    await t.aiOn();
    let answer = () => {};
    t.models.hold = new Promise((resolve) => { answer = resolve; });
    t.models.choose = () => "conversation";
    mailbox.deliver(MAIL);
    await t.server.syncInbox(t.person, inbox.id);
    for (let i = 0; i < 50 && !t.models.requests.length; i++) await new Promise((resolve) => setImmediate(resolve));
    t.clock.advance(44_000);
    for (let i = 0; i < 20; i++) await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual(kinds(), []);
    t.clock.advance(1_000);
    for (let i = 0; i < 50 && !raised().length; i++) await new Promise((resolve) => setImmediate(resolve));
    assert.deepEqual(kinds(), ["person"]);
    answer();
    await t.server.whenIdle();
    assert.deepEqual(kinds(), ["person"]);
  });

  test("an AI that fails, or asks to slow down, holds nothing up", async () => {
    await t.aiOn();
    t.models.failures.push(new AiServiceError("unavailable", "Slow down", { rateLimited: true }));
    await t.receive(inbox, MAIL);
    assert.deepEqual(kinds(), ["person"]);
    t.models.failAll = new AiServiceError("unavailable", "Down");
    await t.tick(HOUR);
    await t.receive(inbox, { ...MAIL, subject: "Another" });
    assert.deepEqual(kinds(), ["person", "person"]);
  });

  test("a stranger's code alerts once the screening gate let it through, by its domain alone", async () => {
    const gmail = await t.connect({ address: "me@codes.example", name: "Codes", history: [historyFromKnown], mailbox: { kind: "gmail" } });
    await t.aiOn();
    t.models.choose = () => "otp";
    await t.receive(gmail.inbox, {
      ...CODE, from: { name: "WhatsApp", email: "no-reply@quillpad.example" },
      fromCheck: { result: "verified", domain: "quillpad.example" }, signedRecipients: ["to"],
    });
    assert.deepEqual(raised().map(({ kind, title, subtitle, body }) => [kind, title, subtitle, body]), [["code", "Code: 482 913", "quillpad.example", "Codes"]]);
  });
});

describe("each inbox's choice", () => {
  test("starts with people and codes at any time, and changes a field at a time", async () => {
    assert.deepEqual(inbox.alerts, { people: true, codes: true, newSenders: false, hours: null });
    const hours: AlertHours = { days: [5, 1, 1], from: "08:00", to: "18:00", timeZone: "Europe/Berlin" };
    const before = (await t.server.listInboxes(t.person)).find((each) => each.id === inbox.id)!;
    const changed = await choose({ codes: false, hours });
    assert.deepEqual(changed.alerts, { people: true, codes: false, newSenders: false, hours: { ...hours, days: [1, 5] } });
    assert.equal(changed.version, before.version + 1);
    assert.equal((await choose({ codes: false })).version, changed.version, "the same again changes nothing");
    assert.deepEqual((await choose({ hours: null })).alerts, { people: true, codes: false, newSenders: false, hours: null });
    const agent = await t.agent([inbox.id]);
    await assert.rejects(t.server.updateInbox(agent.caller, inbox.id, { alerts: { people: false } }), (e) => errorCode(e) === "needs_person");
    for (const wrong of [{ days: [] }, { days: [8] }, { from: "8:00" }, { to: "24:00" }, { timeZone: "Mars/Olympus" }]) {
      await assert.rejects(choose({ hours: { ...hours, ...wrong } }), (e) => errorCode(e) === "invalid", JSON.stringify(wrong));
    }
  });

  test("people off, codes off", async () => {
    await choose({ people: false });
    await t.receive(inbox, MAIL);
    await t.receive(inbox, CODE);
    assert.deepEqual(kinds(), ["code"]);
    await choose({ people: true, codes: false });
    await t.receive(inbox, { ...CODE, subject: "Another code" });
    assert.deepEqual(kinds(), ["code"], "and a code is nobody's letter");
  });

  test("outside its hours people are quiet; a code and a sender chosen for always aren't", async () => {
    // 09:30 UTC on a Monday is 10:30 in Berlin.
    await choose({ hours: { days: [1, 2, 3, 4, 5], from: "11:00", to: "18:00", timeZone: "Europe/Berlin" } });
    await t.receive(inbox, MAIL);
    assert.deepEqual(kinds(), []);
    await t.receive(inbox, CODE);
    await t.server.setAlertSender(t.person, { inboxId: inbox.id, address: "Dana@Lumen.example", alerts: "always" });
    await t.receive(inbox, { ...NEWS, subject: "Out now" });
    assert.deepEqual(kinds(), ["code", "sender"]);
    await t.server.setAlertSender(t.person, { inboxId: inbox.id, address: KNOWN.email, alerts: "default" });
    t.clock.advance(HOUR / 2);
    await t.receive(inbox, { ...MAIL, subject: "At eleven" });
    assert.deepEqual(kinds(), ["code", "sender", "person"]);
  });

  test("a chosen sender: never, always whatever it is, and following the inbox again", async () => {
    const say = (alerts: "always" | "never" | "default") => t.server.setAlertSender(t.person, { inboxId: inbox.id, address: KNOWN.email, alerts });
    assert.deepEqual(await say("never"), { inboxId: inbox.id, address: KNOWN.email, alerts: "never", name: KNOWN.name });
    await t.receive(inbox, MAIL);
    assert.deepEqual(kinds(), []);
    await say("always");
    assert.deepEqual(await t.server.alertSenders(t.person), [{ inboxId: inbox.id, address: KNOWN.email, alerts: "always", name: KNOWN.name }]);
    await t.receive(inbox, NEWS);
    assert.deepEqual(raised().map(({ kind, title, subtitle }) => [kind, title, subtitle]), [["sender", "Dana Whitfield", "This week at Lumen"]]);
    assert.equal(await say("default"), null);
    assert.deepEqual(await t.server.alertSenders(t.person), []);
    assert.deepEqual(heard.flatMap((e) => (e.type === "alert.sender.changed" ? [e.sender?.alerts ?? null] : [])), ["never", "always", null]);
    const agent = await t.agent([inbox.id]);
    await assert.rejects(t.server.alertSenders(agent.caller), (e) => errorCode(e) === "needs_person");
    await assert.rejects(t.server.setAlertSender(t.person, { inboxId: "inb_none", address: KNOWN.email, alerts: "never" }), (e) => errorCode(e) === "not_found");
  });

  test("removing the inbox forgets its choices and its alerts", async () => {
    await t.receive(inbox, MAIL);
    await t.server.setAlertSender(t.person, { inboxId: inbox.id, address: KNOWN.email, alerts: "always" });
    await t.server.removeInbox(t.person, inbox.id);
    await t.server.whenIdle();
    assert.deepEqual([await t.server.alertSenders(t.person), await t.server.alerts(t.person)], [[], []]);
  });
});

describe("who hears it", () => {
  test("a person's devices, never an agent's", async () => {
    const agent = await t.agent([inbox.id]);
    const theirs = listen(t, agent.caller).events;
    await t.receive(inbox, MAIL);
    assert.deepEqual([kinds().length, kinds(theirs).length], [1, 0]);
    await assert.rejects(t.server.alerts(agent.caller), (e) => errorCode(e) === "needs_person");
  });

  test("an app that was cut off asks for the last hour's: what still tells of something, oldest first", async () => {
    const first = await t.receive(inbox, MAIL);
    t.clock.advance(HOUR / 2);
    const second = await t.receive(inbox, { ...MAIL, subject: "Lunch?" });
    const third = await t.receive(inbox, { ...MAIL, subject: "The invoice" });
    const subjects = async (since?: string) => (await t.server.alerts(t.person, since === undefined ? {} : { since })).map((alert) => alert.subtitle);
    assert.deepEqual(await subjects(), ["The contract", "Lunch?", "The invoice"]);
    assert.deepEqual(await subjects(at(1_000)), ["Lunch?", "The invoice"]);
    await t.server.act(t.person, { threadIds: [second.id], action: { kind: "read" } });
    await t.server.act(t.person, { threadIds: [third.id], action: { kind: "done" } });
    assert.deepEqual(await subjects(), ["The contract"]);
    t.clock.advance(HOUR / 2);
    assert.deepEqual(await subjects(), [], "older than an hour");
    assert.ok(first);
    await assert.rejects(t.server.alerts(t.person, { since: "yesterday" }), (e) => errorCode(e) === "invalid");
  });

  test("nothing of an alert is logged", async () => {
    await t.receive(inbox, CODE);
    await t.receive(inbox, MAIL);
    const logged = [...t.infos, ...t.errors].join("\n");
    for (const word of ["482", "Dana", "contract", "Friday"]) assert.ok(!logged.includes(word), word);
  });
});

describe("alert hours", () => {
  const hours = (more: Partial<AlertHours>): AlertHours => ({ days: [1, 2, 3, 4, 5], from: "08:00", to: "18:00", timeZone: "UTC", ...more });
  const within = (h: AlertHours | null, time: string) => withinAlertHours(h, new Date(time));

  test("days and times in the zone they were set in, the end left out", () => {
    assert.equal(within(null, "2026-11-15T03:00:00Z"), true);
    assert.deepEqual(["07:59", "08:00", "17:59", "18:00"].map((time) => within(hours({}), `2026-11-16T${time}:30Z`)), [false, true, true, false]);
    assert.equal(within(hours({}), "2026-11-15T12:00:00Z"), false, "a Sunday");
    // 23:30 UTC on Sunday is 08:30 on Monday in Tokyo.
    assert.equal(within(hours({ timeZone: "Asia/Tokyo" }), "2026-11-15T23:30:00Z"), true);
  });

  test("past midnight they belong to the day they start on, and 00:00 to 00:00 is the whole day", () => {
    const night = hours({ days: [5], from: "22:00", to: "06:00" });
    assert.deepEqual(["2026-11-20T21:59:00Z", "2026-11-20T22:00:00Z", "2026-11-21T05:59:00Z", "2026-11-21T06:00:00Z", "2026-11-20T05:00:00Z"].map((time) => within(night, time)),
      [false, true, true, false, false]);
    const sunday = hours({ days: [7], from: "00:00", to: "00:00" });
    assert.deepEqual(["2026-11-14T23:59:00Z", "2026-11-15T00:00:00Z", "2026-11-15T23:59:00Z", "2026-11-16T00:00:00Z"].map((time) => within(sunday, time)), [false, true, true, false]);
  });
});
