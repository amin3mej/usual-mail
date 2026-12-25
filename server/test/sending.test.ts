// Who a mail is from and what it says as it goes out (docs/contract-sending.md): the address and name people see, an
// inbox's signature, a reply's place in its conversation, a quoted and a forwarded mail.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { ServiceError, type Inbox } from "@usualmail/core";
import type { MemoryMailbox } from "../src/testing/index.ts";
import { textHtml, writtenDate } from "../src/sending/write.ts";
import { at, DAY, HOUR, historyFromKnown, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

const ACME = "hello@acme.example";
const BILLING = "billing@acme.example";
const code = (error: unknown) => (error instanceof ServiceError ? error.code : String(error));

let t: TestServer;
beforeEach(async () => { t = await makeServer(); });
afterEach(() => t.close());

const connect = (kind: "imap" | "gmail" = "imap", sendAs?: MemoryMailbox["sendAs"]) => t.connect({
  address: ACME, name: "Acme", mailbox: { kind }, history: [historyFromKnown],
}).then(async (made) => {
  if (sendAs) {
    made.mailbox.sendAs = sendAs;
    // Asked again after six hours, at the next good sync.
    await t.tick(6 * HOUR);
    await t.sync(made.inbox);
  }
  return made;
});
const inboxNow = async (inbox: Inbox) => (await t.server.listInboxes(t.person)).find((i) => i.id === inbox.id)!;

describe("the addresses an inbox sends from, and the names people see", () => {
  test("a new inbox sends from its own address, under its name in Usual Mail until the mailbox says another", async () => {
    const { inbox } = await connect();
    assert.deepEqual(inbox.sending, { addresses: [{ email: ACME, name: "Acme", source: "inbox" }], name: null, signature: "" });
  });

  test("the name on the newest mail sent from it is the one people see, without a new version when nothing changes", async () => {
    const heard = listen(t);
    const { inbox } = await t.connect({
      address: ACME, name: "Work",
      history: [
        { ...historyFromKnown, from: { name: "Old name", email: ACME }, to: [KNOWN], subject: "Older", outgoing: true, date: at(-20 * DAY) },
        { ...historyFromKnown, from: { name: "Robin at Acme", email: ACME }, to: [KNOWN], subject: "Newer", outgoing: true, date: at(-10 * DAY) },
      ],
    });
    const now = await inboxNow(inbox);
    assert.deepEqual(now.sending!.addresses, [{ email: ACME, name: "Robin at Acme", source: "inbox" }]);
    assert.ok(heard.events.some((e) => e.type === "inbox.changed" && e.inbox.sending?.addresses[0]!.name === "Robin at Acme"), "apps hear of it");
    await t.tick(7 * HOUR);
    await t.sync(inbox);
    assert.equal((await inboxNow(inbox)).version, now.version, "asked again, nothing new: no version");
  });

  test("the name stays when none of the newest 500 conversations has one", async () => {
    const { inbox, mailbox } = await t.connect({
      address: ACME, name: "Work",
      history: [{ ...historyFromKnown, from: { name: "Robin at Acme", email: ACME }, to: [KNOWN], subject: "Sent", outgoing: true, date: at(-20 * DAY) }],
    });
    for (let i = 0; i < 501; i += 1) mailbox.deliver({ from: KNOWN, subject: `Later ${i}`, text: "Hello", date: at(-i * 1_000) });
    await t.sync(inbox);
    await t.tick(7 * HOUR);
    await t.sync(inbox);
    assert.equal((await inboxNow(inbox)).sending!.addresses[0]!.name, "Robin at Acme");
  });

  test("Gmail's own addresses come with Gmail's names; one without a name takes the account's", async () => {
    const { inbox } = await connect("gmail", [
      { email: "Hello@acme.example", name: "Acme Studio" }, { email: BILLING, name: "Acme Billing" }, { email: "team@acme.example", name: "" },
    ]);
    assert.deepEqual((await inboxNow(inbox)).sending!.addresses, [
      { email: ACME, name: "Acme Studio", source: "inbox" },
      { email: BILLING, name: "Acme Billing", source: "mailbox" },
      { email: "team@acme.example", name: "Acme Studio", source: "mailbox" },
    ]);
    await assert.rejects(t.server.updateInbox(t.person, inbox.id, { sending: { aliases: [{ email: "x@acme.example" }] } }),
      (e) => code(e) === "invalid" && /Send mail as/.test((e as Error).message));
  });

  test("a mailbox that won't say keeps what was known, and its sync is still good", async () => {
    const { inbox, mailbox } = await connect("gmail", [{ email: ACME, name: "Acme Studio" }]);
    mailbox.failSendAs = "Gmail said no";
    await t.tick(7 * HOUR);
    await t.sync(inbox);
    const now = await inboxNow(inbox);
    assert.equal(now.status, "ok");
    assert.equal(now.sending!.addresses[0]!.name, "Acme Studio");
    assert.ok(t.infos.some((line) => line.includes("Gmail said no")));
  });

  test("the person's name, signature and added addresses: cleaned, kept once each, and a person's to change", async () => {
    const { inbox } = await t.connect({ address: ACME, name: "Acme", agentAccess: true, history: [historyFromKnown] });
    const changed = await t.server.updateInbox(t.person, inbox.id, { sending: {
      name: "  Robin Vale ", signature: "Robin\r\nAcme\n\n", aliases: [{ email: "Billing@Acme.example", name: "Acme\nBilling" }, { email: ACME }, { email: BILLING }, { email: "robin@acme.example" }],
    } });
    assert.deepEqual(changed.sending, {
      addresses: [
        { email: ACME, name: "Robin Vale", source: "inbox" },
        { email: BILLING, name: "Acme Billing", source: "person" },
        { email: "robin@acme.example", name: "Robin Vale", source: "person" },
      ],
      name: "Robin Vale", signature: "Robin\nAcme",
    });
    assert.ok(changed.version > inbox.version);
    const same = await t.server.updateInbox(t.person, inbox.id, { sending: { name: "Robin Vale", signature: "Robin\nAcme" } });
    assert.equal(same.version, changed.version, "nothing changed: no version");
    const back = await t.server.updateInbox(t.person, inbox.id, { sending: { name: null, aliases: [] } });
    assert.deepEqual(back.sending!.addresses, [{ email: ACME, name: "Acme", source: "inbox" }]);
    assert.equal(back.sending!.signature, "Robin\nAcme", "what the patch leaves out stays");
    const agent = await t.agent([inbox.id]);
    await assert.rejects(t.server.updateInbox(agent.caller, inbox.id, { sending: { signature: "Sent by a robot" } }), (e) => code(e) === "needs_person");
    await assert.rejects(t.server.updateInbox(t.person, inbox.id, { sending: { signature: "x".repeat(2001) } }), (e) => code(e) === "invalid");
    await assert.rejects(t.server.updateInbox(t.person, inbox.id, { sending: { name: "Robin\r\nBcc: x@y.example" } }), (e) => code(e) === "invalid");
  });
});

describe("the address a draft goes out from", () => {
  test("a reply goes out from the address the mail came to; anything else from the inbox's own", async () => {
    const { inbox, mailbox } = await connect("gmail", [{ email: ACME, name: "Acme" }, { email: BILLING, name: "Acme Billing" }]);
    const thread = await t.receive(inbox, { from: KNOWN, to: [{ email: "someone@else.example" }], cc: [{ email: "BILLING@acme.example" }], subject: "Invoice 12", text: "Attached.", date: at(-HOUR) });
    const message = (await t.server.thread(t.person, thread.id)).messages[0]!;
    const reply = await t.server.saveDraft(t.person, { inboxId: inbox.id, threadId: thread.id, inReplyToMessageId: message.id, to: [KNOWN], subject: "Re: Invoice 12", body: "Paid." });
    assert.equal(reply.from, BILLING);
    const fresh = await t.server.saveDraft(t.person, { inboxId: inbox.id, to: [KNOWN], subject: "Hello", body: "Hi" });
    assert.equal(fresh.from, ACME);
    assert.equal((await t.server.sendDraft(t.person, reply.id)).state, "sent");
    assert.deepEqual(mailbox.sent.at(-1)!.from, { name: "Acme Billing", email: BILLING });
    // The answer to one's own mail goes out as that one did.
    await t.server.whenIdle();
    const own = (await t.server.thread(t.person, thread.id)).messages.find((m) => m.outgoing)!;
    const second = await t.server.saveDraft(t.person, { inboxId: inbox.id, threadId: thread.id, inReplyToMessageId: own.id, to: [KNOWN], subject: "Re: Invoice 12", body: "And thanks." });
    assert.equal(second.from, BILLING);
  });

  test("one the person names is kept across changes; an address that isn't the inbox's is refused, also once taken away", async () => {
    const { inbox, mailbox } = await connect();
    await t.server.updateInbox(t.person, inbox.id, { sending: { aliases: [{ email: BILLING, name: "Acme Billing" }] } });
    const draft = await t.server.saveDraft(t.person, { inboxId: inbox.id, from: "Billing@acme.example", to: [KNOWN], subject: "Hi", body: "One" });
    assert.equal(draft.from, BILLING);
    const changed = await t.server.saveDraft(t.person, { id: draft.id, inboxId: inbox.id, to: [KNOWN], subject: "Hi", body: "Two" });
    assert.equal(changed.from, BILLING, "left out: as it was");
    await assert.rejects(t.server.saveDraft(t.person, { inboxId: inbox.id, from: "ceo@lumen.example", to: [KNOWN], subject: "Hi", body: "x" }), (e) => code(e) === "invalid");
    await t.server.updateInbox(t.person, inbox.id, { sending: { aliases: [] } });
    await assert.rejects(t.server.sendDraft(t.person, draft.id), (e) => code(e) === "invalid");
    assert.equal(mailbox.sent.length, 0);
    assert.equal((await t.server.listDrafts(t.person, {})).items[0]!.state, "draft", "still there to be given another");
  });

  test("a new mail's draft moves to another inbox and takes its address; a reply can't", async () => {
    const { inbox } = await connect();
    const other = await t.connect({ address: "shop@harbor.example", name: "Harbor", history: [historyFromKnown] });
    const heard = listen(t);
    const draft = await t.server.saveDraft(t.person, { inboxId: inbox.id, to: [KNOWN], subject: "Hi", body: "Hello" });
    const moved = await t.server.saveDraft(t.person, { id: draft.id, inboxId: other.inbox.id, to: [KNOWN], subject: "Hi", body: "Hello" });
    assert.deepEqual([moved.inboxId, moved.from], [other.inbox.id, "shop@harbor.example"]);
    assert.deepEqual(heard.events.filter((e) => e.type.startsWith("draft.")).slice(1).map((e) => e.type === "draft.removed" ? [e.type, e.inboxId] : [e.type]),
      [["draft.removed", inbox.id], ["draft.changed"]]);
    const thread = await t.receive(inbox, { from: KNOWN, subject: "Question", text: "?", date: at(-HOUR) });
    const reply = await t.server.saveDraft(t.person, { inboxId: inbox.id, threadId: thread.id, to: [KNOWN], subject: "Re: Question", body: "!" });
    await assert.rejects(t.server.saveDraft(t.person, { id: reply.id, inboxId: other.inbox.id, to: [KNOWN], subject: "Re: Question", body: "!" }), (e) => code(e) === "invalid");
  });
});

describe("what goes out", () => {
  test("plain words in both forms, with the inbox's signature, and links made from escaped text only", async () => {
    const { inbox, mailbox } = await connect();
    await t.server.updateInbox(t.person, inbox.id, { sending: { signature: "Robin Vale\nacme.example" } });
    const body = "Hi Dana,\n\nsee https://acme.example/a?b=1&c=2, or <b>call</b> us.\n  Two spaces.\n\nBest";
    const draft = await t.server.saveDraft(t.person, { inboxId: inbox.id, to: [KNOWN], subject: "Hi", body });
    await t.server.sendDraft(t.person, draft.id);
    const sent = mailbox.sent[0]!;
    assert.equal(sent.text, `${body}\n\n-- \nRobin Vale\nacme.example`);
    assert.match(sent.html!, /<p dir="auto"[^>]*>Hi Dana,<\/p>/);
    assert.match(sent.html!, /<a href="https:\/\/acme\.example\/a\?b=1&amp;c=2">https:\/\/acme\.example\/a\?b=1&amp;c=2<\/a>, or &lt;b&gt;call&lt;\/b&gt; us\.<br>/);
    assert.match(sent.html!, /-- <br>Robin Vale<br>acme\.example/);
    assert.ok(!sent.html!.includes("<b>"), "nothing typed is markup");
    assert.deepEqual([sent.inReplyTo, sent.references, sent.files], [undefined, undefined, undefined]);
  });

  test("a reply names its conversation and quotes the mail under it, without its trackers", async () => {
    const { inbox, mailbox } = await connect();
    const thread = await t.receive(inbox, {
      from: KNOWN, replyTo: [{ email: "office@lumen.example" }], subject: "Offer", messageId: "offer-1@lumen.example", date: "2026-11-16T08:12:00Z",
      text: "Is this right?\n> an earlier line", html: `<p>Is this <b>right</b>?</p><img src="https://track.lumen.example/open.gif" width="1" height="1"><img src="https://lumen.example/chart.png"><img src="cid:logo@lumen.example">`,
    });
    const message = (await t.server.thread(t.person, thread.id)).messages[0]!;
    assert.deepEqual(message.replyTo, [{ email: "office@lumen.example" }], "apps answer to where the sender asks");
    const draft = await t.server.saveDraft(t.person, { inboxId: inbox.id, threadId: thread.id, inReplyToMessageId: message.id, quote: true, to: [KNOWN], subject: "Re: Offer", body: "Yes." });
    assert.equal(draft.quote, true);
    await t.server.sendDraft(t.person, draft.id, { tz: "Europe/Berlin" });
    const sent = mailbox.sent[0]!;
    assert.equal(sent.text, "Yes.\n\nOn 16 November 2026 at 09:12, Dana Whitfield <dana@lumen.example> wrote:\n> Is this right?\n>> an earlier line");
    assert.match(sent.html!, /<blockquote type="cite"[^>]*><p>Is this <b>right<\/b>\?<\/p>/);
    assert.ok(!sent.html!.includes("track.lumen.example"), "a tracker isn't passed on");
    assert.ok(sent.html!.includes("https://lumen.example/chart.png"), "a picture from the web stays as it was");
    assert.ok(!sent.html!.includes("cid:"), "a picture inside the answered mail isn't carried");
    assert.deepEqual([sent.inReplyTo, sent.references], ["offer-1@lumen.example", ["offer-1@lumen.example"]]);
    assert.equal(sent.threadKey, mailbox.messages().find((m) => m.messageId === "offer-1@lumen.example")!.threadKey);
  });

  test("a forward starts its own conversation and carries the mail with its head", async () => {
    const { inbox, mailbox } = await connect();
    const thread = await t.receive(inbox, {
      from: KNOWN, to: [{ name: "Acme", email: ACME }], cc: [{ email: "legal@lumen.example" }], subject: "Contract <2027>", text: "Here it is.", date: "2026-11-16T08:12:00Z",
    });
    const message = (await t.server.thread(t.person, thread.id)).messages[0]!;
    await assert.rejects(t.server.saveDraft(t.person, { inboxId: inbox.id, threadId: thread.id, forwardOf: message.id, to: [KNOWN], subject: "Fwd", body: "" }), (e) => code(e) === "invalid");
    const other = await t.connect({ address: "shop@harbor.example", history: [historyFromKnown] });
    await assert.rejects(t.server.saveDraft(t.person, { inboxId: other.inbox.id, forwardOf: message.id, to: [KNOWN], subject: "Fwd", body: "" }), (e) => code(e) === "invalid", "another inbox's mail");
    const draft = await t.server.saveDraft(t.person, { inboxId: inbox.id, forwardOf: message.id, to: [{ email: "tax@people.example" }], subject: "Fwd: Contract <2027>", body: "For you." });
    assert.equal(draft.forwardOf, message.id);
    await t.server.sendDraft(t.person, draft.id, { tz: "UTC" });
    const sent = mailbox.sent[0]!;
    assert.equal(sent.text, [
      "For you.", "", "---------- Forwarded message ----------", "From: Dana Whitfield <dana@lumen.example>", "Date: 16 November 2026 at 08:12 UTC",
      "Subject: Contract <2027>", "To: Acme <hello@acme.example>", "Cc: legal@lumen.example", "", "Here it is.",
    ].join("\n"));
    assert.match(sent.html!, /Subject: Contract &lt;2027&gt;/);
    assert.deepEqual([sent.inReplyTo, sent.threadKey], [undefined, undefined]);
    await t.server.whenIdle();
    assert.notEqual((await t.threadBySubject("Fwd: Contract <2027>")).id, thread.id);
  });

  test("a mail that is only text goes on as it came: links whole, indentation, columns and tabs kept, in both forms", async () => {
    const { inbox, mailbox } = await connect();
    const link = "https://docs.example/d/1AbC/edit?usp=sharing&x=2";
    const text = `\n\n  Hi,\nthe plan: ${link}.\n\n    if (a) {\n        run();\n    }\n\nName      Price\nDesk\t120\n-----------------\n\nDana\n`;
    const thread = await t.receive(inbox, { from: KNOWN, subject: "The plan", text });
    const message = (await t.server.thread(t.person, thread.id)).messages[0]!;
    const forward = await t.server.saveDraft(t.person, { inboxId: inbox.id, forwardOf: message.id, to: [KNOWN], subject: "Fwd: The plan", body: "" });
    await t.server.sendDraft(t.person, forward.id);
    const reply = await t.server.saveDraft(t.person, { inboxId: inbox.id, threadId: thread.id, inReplyToMessageId: message.id, quote: true, to: [KNOWN], subject: "Re: The plan", body: "Thanks" });
    await t.server.sendDraft(t.person, reply.id);
    const [passedOn, answer] = mailbox.sent;
    const own = text.slice(2, -1);
    assert.ok(passedOn!.text.endsWith(`\n\n${own}`), passedOn!.text);
    assert.ok(answer!.text.endsWith(`wrote:\n${own.split("\n").map((line) => (line ? `> ${line}` : ">")).join("\n")}`), answer!.text);
    for (const { html } of [passedOn!, answer!]) {
      assert.ok(html!.includes(`the plan: <a href="${link.replace("&", "&amp;")}">${link.replace("&", "&amp;")}</a>.</p>`), html);
      assert.ok(html!.includes(`&nbsp;&nbsp;&nbsp; if (a) {<br>${"&nbsp;".repeat(7)} run();<br>`), html);
      assert.ok(html!.includes(`Name${"&nbsp;".repeat(5)} Price<br>Desk&nbsp;&nbsp;&nbsp; 120<br>-----------------</p>`), "a tab goes on at the eighth column");
    }
  });

  test("the text beside a mail's HTML is its own text part, or its HTML's words with each link's address after them", async () => {
    const { inbox, mailbox } = await connect();
    const html = '<p>Hi, <a href="https://docs.example/d/1">here is the plan</a>.</p><p>And https://acme.example/x</p>';
    const words = "Hi, here is the plan <https://docs.example/d/1>.\n\nAnd https://acme.example/x";
    const passOn = async (mail: { text?: string; html: string }) => {
      const thread = await t.receive(inbox, { from: KNOWN, subject: `The plan, ${mailbox.sent.length}`, ...mail });
      const message = (await t.server.thread(t.person, thread.id)).messages[0]!;
      const draft = await t.server.saveDraft(t.person, { inboxId: inbox.id, forwardOf: message.id, to: [KNOWN], subject: "Fwd", body: "" });
      await t.server.sendDraft(t.person, draft.id);
      const sent = mailbox.sent.at(-1)!;
      assert.ok(sent.html!.includes(mail.html), "the HTML goes on as it was");
      return sent.text.slice(sent.text.indexOf("To: hello@acme.example") + 24);
    };
    assert.equal(await passOn({ html }), words, "no text part");
    assert.equal(await passOn({ html, text: "Hi, here is the plan.\n\nAnd https://acme.example/x" }), words, "one that says the same without the link, as one is stored");
    assert.equal(await passOn({ html, text: "<html><body><p>Hi</p></body></html>" }), words, "one that is HTML source");
    assert.equal(await passOn({ html, text: "View online" }), words, "a stub");
    const own = "Hi, here is the plan: https://docs.example/d/1\n\n> what you asked";
    assert.equal(await passOn({ html, text: own }), own, "its own words, in its own way");
    assert.equal(await passOn({ html: "<p>One  two</p>", text: "One\n    two" }), "One\n    two", "nothing gained from the HTML: as it came");
  });

  test("a very long text goes out as one block, so it can't grow to many times its length", () => {
    const html = textHtml("a\n\n<b>\n\n".repeat(30_000));
    assert.match(html, /^<pre dir="auto" style="margin:0;font:inherit;white-space:pre-wrap">a\n\n&lt;b&gt;/);
    assert.ok(html.length < 700_000, `${html.length}`);
  });

  test("a mail without words of its own is still a mail: a forward alone, an empty reply", async () => {
    const { inbox, mailbox } = await connect();
    const thread = await t.receive(inbox, { from: KNOWN, subject: "Photos", text: "Look.", date: at(-HOUR) });
    const message = (await t.server.thread(t.person, thread.id)).messages[0]!;
    const forward = await t.server.saveDraft(t.person, { inboxId: inbox.id, forwardOf: message.id, to: [KNOWN], subject: "Fwd: Photos", body: "" });
    assert.equal((await t.server.sendDraft(t.person, forward.id)).state, "sent");
    assert.match(mailbox.sent[0]!.text, /^\n\n---------- Forwarded message|^---------- Forwarded message/);
    const empty = await t.server.saveDraft(t.person, { inboxId: inbox.id, threadId: thread.id, to: [KNOWN], subject: "Re: Photos", body: "" });
    assert.equal((await t.server.sendDraft(t.person, empty.id)).state, "sent");
    assert.equal(mailbox.sent[1]!.text, "");
  });

  test("dates are written in the zone asked for; one that isn't a zone reads as UTC and says so", () => {
    const ms = Date.parse("2026-07-01T22:05:00Z");
    assert.equal(writtenDate(ms, "Asia/Tokyo"), "2 July 2026 at 07:05");
    assert.equal(writtenDate(ms, "Not/AZone"), "1 July 2026 at 22:05 UTC");
  });

  test("text as HTML: blocks, runs of spaces, addresses with a full stop after them, and a script tag that stays text", () => {
    assert.equal(textHtml("a\nb\n\n\nc"), `<p dir="auto" style="margin:0 0 1em">a<br>b</p>\n<p dir="auto" style="margin:0 0 1em">c</p>`);
    assert.match(textHtml("Write to ann@people.example."), /<a href="mailto:ann@people\.example">ann@people\.example<\/a>\./);
    assert.match(textHtml("(see https://acme.example/x)"), /\(see <a href="https:\/\/acme\.example\/x">https:\/\/acme\.example\/x<\/a>\)/);
    assert.match(textHtml("a   b"), /a&nbsp;&nbsp; b/);
    assert.match(textHtml("https://acme.example/x or"), /<\/a> or</, "a space after a link breaks like any other");
    assert.match(textHtml("(https://acme.example/a_(b)) and https://acme.example/c)."), /a_\(b\)\)<\/a> and <a href="https:\/\/acme\.example\/c">https:\/\/acme\.example\/c<\/a>\)\./);
    assert.match(textHtml("-ann@people.example"), />-<a href="mailto:ann@people\.example">/);
    for (const none of ["https://.", "--@people.example", "a@b", `${"x".repeat(65)}@people.example`]) assert.ok(!textHtml(none).includes("<a "), none);
    assert.ok(!/<script/i.test(textHtml(`<script>alert(1)</script> https://x.example/"onmouseover="alert(1)`)));
    assert.ok(!/ onmouseover=/.test(textHtml(`https://x.example/"onmouseover="alert(1)`)));
  });
});
