// Files on a draft (docs/contract-sending.md, "Files") and whom to write to, over the service and over HTTP: kept in the
// store until the draft is sent or deleted, a forwarded mail's read from its mailbox, real attachments in what goes out.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { ServiceError, type Draft, type Inbox } from "@usualmail/core";
import { createApp } from "../src/rest/app.ts";
import { draftFileParts, draftFiles } from "../src/db/index.ts";
import type { MemoryMailbox } from "../src/testing/index.ts";
import { at, DAY, HOUR, historyFromKnown, KNOWN, makeServer, type TestServer } from "./helpers.ts";

const code = (error: unknown) => (error instanceof ServiceError ? error.code : String(error));
const bytes = (size: number, seed = 1) => Uint8Array.from({ length: size }, (_, i) => (i * 31 + seed) % 256);
const PDF = { mimeType: "application/pdf" };

let t: TestServer;
let inbox: Inbox;
let mailbox: MemoryMailbox;
const open = async (limits?: { draftFileBytes?: number }) => {
  t = await makeServer(limits ? { limits } : {});
  ({ inbox, mailbox } = await t.connect({ address: "hello@acme.example", name: "Acme", agentAccess: true, history: [historyFromKnown] }));
};
beforeEach(() => open());
afterEach(() => t.close());

const write = (more: Partial<Parameters<TestServer["server"]["saveDraft"]>[1]> = {}): Promise<Draft> =>
  t.server.saveDraft(t.person, { inboxId: inbox.id, to: [KNOWN], subject: "Files", body: "Here.", ...more });
const left = async () => [(await t.host.db.select().from(draftFiles)).length, (await t.host.db.select().from(draftFileParts)).length];

describe("files a person adds", () => {
  test("they go out as real attachments with their bytes, in the order added, and leave the store", async () => {
    const draft = await write();
    assert.deepEqual(draft.files, []);
    // Over two parts of a megabyte, so it is read back in pieces.
    const big = bytes(2 * 1024 * 1024 + 12_345);
    await t.server.addDraftFile(t.person, draft.id, { filename: "C:\\Users\\me\\Angebot März.pdf", mimeType: "Application/PDF; name=x", content: big });
    t.clock.advance(1);
    const both = await t.server.addDraftFile(t.person, draft.id, { filename: "", mimeType: "nonsense", content: bytes(3) });
    assert.deepEqual(both.files!.map((f) => [f.filename, f.mimeType, f.size]), [["Angebot März.pdf", "application/pdf", big.length], ["file", "application/octet-stream", 3]]);
    assert.ok(both.version > draft.version);
    assert.deepEqual(await left(), [2, 4]);
    const read = await t.server.draftFile(t.person, draft.id, both.files![0]!.id);
    assert.deepEqual(Buffer.from(read.content), Buffer.from(big));
    const changed = await write({ id: draft.id, body: "Changed" });
    assert.equal(changed.files!.length, 2, "changing the words keeps the files");
    await t.server.sendDraft(t.person, draft.id);
    const files = mailbox.sent[0]!.files!;
    assert.deepEqual(files.map((f) => [f.filename, f.contentId]), [["Angebot März.pdf", undefined], ["file", undefined]]);
    assert.deepEqual(Buffer.from(files[0]!.content), Buffer.from(big));
    assert.deepEqual(await left(), [0, 0]);
  });

  test("a sent draft kept for its note keeps no files; one that failed keeps them, to be sent again", async () => {
    const draft = await write();
    await t.server.addDraftFile(t.person, draft.id, { ...PDF, filename: "a.pdf", content: bytes(10) });
    mailbox.failSend = "550 refused";
    assert.equal((await t.server.sendDraft(t.person, draft.id)).files!.length, 1);
    mailbox.failSend = null;
    assert.equal((await t.server.addDraftFile(t.person, draft.id, { ...PDF, filename: "b.pdf", content: bytes(10) })).state, "draft", "a changed failed draft is a draft again");
    mailbox.sendNote = "No copy was saved to Sent";
    const sent = await t.server.sendDraft(t.person, draft.id);
    assert.deepEqual([sent.state, sent.note, sent.files], ["sent", "No copy was saved to Sent", []]);
    assert.equal(mailbox.sent[0]!.files!.length, 2);
    assert.deepEqual(await left(), [0, 0]);
  });

  test("taken off, deleted with the draft, and deleted with the inbox", async () => {
    const draft = await write();
    const one = await t.server.addDraftFile(t.person, draft.id, { ...PDF, filename: "a.pdf", content: bytes(10) });
    const none = await t.server.removeDraftFile(t.person, draft.id, one.files![0]!.id);
    assert.deepEqual(none.files, []);
    await assert.rejects(t.server.removeDraftFile(t.person, draft.id, one.files![0]!.id), (e) => code(e) === "not_found");
    await t.server.addDraftFile(t.person, draft.id, { ...PDF, filename: "a.pdf", content: bytes(10) });
    await t.server.deleteDraft(t.person, draft.id);
    assert.deepEqual(await left(), [0, 0]);
    const other = await write();
    await t.server.addDraftFile(t.person, other.id, { ...PDF, filename: "a.pdf", content: bytes(10) });
    await t.server.removeInbox(t.person, inbox.id);
    assert.deepEqual(await left(), [0, 0]);
  });

  test("too much together is refused in words a person reads, and nothing is stored", async () => {
    await t.close();
    await open({ draftFileBytes: 1_500_000 });
    assert.deepEqual((await t.server.info()).sending, { maxFilesBytes: 1_500_000 });
    const draft = await write();
    await t.server.addDraftFile(t.person, draft.id, { ...PDF, filename: "a.pdf", content: bytes(1_000_000) });
    await assert.rejects(t.server.addDraftFile(t.person, draft.id, { ...PDF, filename: "b.pdf", content: bytes(600_000) }), (e) =>
      code(e) === "invalid" && (e as Error).message === "These files are too large to send: 1.5 MB together, and this server sends at most 1.4 MB");
    assert.equal((await t.server.listDrafts(t.person, {})).items[0]!.files!.length, 1);
  });

  test("an agent adds files only to a draft an agent wrote; one without access sees none", async () => {
    const agent = await t.agent([inbox.id]);
    const mine = await write();
    const file = { ...PDF, filename: "a.pdf", content: bytes(10) };
    await assert.rejects(t.server.addDraftFile(agent.caller, mine.id, file), (e) => code(e) === "needs_person");
    const theirs = await t.server.saveDraft(agent.caller, { inboxId: inbox.id, to: [KNOWN], subject: "By an agent", body: "x" });
    const added = await t.server.addDraftFile(agent.caller, theirs.id, file);
    assert.deepEqual(added.createdBy, agent.caller.actor);
    const other = await t.connect({ address: "shop@harbor.example", agentAccess: true, history: [historyFromKnown] });
    const stranger = await t.agent([other.inbox.id]);
    await assert.rejects(t.server.draftFile(stranger.caller, theirs.id, added.files![0]!.id), (e) => code(e) === "not_found");
    // A person who takes a file off it has changed it: it is theirs now.
    assert.deepEqual((await t.server.removeDraftFile(t.person, theirs.id, added.files![0]!.id)).createdBy, t.person.actor);
    await assert.rejects(t.server.addDraftFile(agent.caller, theirs.id, file), (e) => code(e) === "needs_person");
  });
});

describe("the files of a forwarded mail", () => {
  const forward = async () => {
    const thread = await t.receive(inbox, {
      from: KNOWN, subject: "Invoice", text: "Attached.", html: `<p>Attached.</p><img src="cid:logo@lumen.example">`, date: at(-HOUR),
      attachments: [
        { id: "1", filename: "invoice.pdf", mimeType: "application/pdf", size: 100, inline: false, data: bytes(100, 1) },
        { id: "2", filename: "terms.pdf", mimeType: "application/pdf", size: 50, inline: false, data: bytes(50, 2) },
        { id: "3", filename: "logo.png", mimeType: "image/png", size: 20, inline: true, contentId: "logo@lumen.example", data: bytes(20, 3) },
        { id: "4", filename: "unused.png", mimeType: "image/png", size: 20, inline: true, contentId: "unused@lumen.example", data: bytes(20, 4) },
      ],
    });
    const message = (await t.server.thread(t.person, thread.id)).messages[0]!;
    return write({ forwardOf: message.id, to: [{ email: "tax@people.example" }], subject: "Fwd: Invoice" });
  };

  test("they come along, can be taken off, and the pictures inside the mail go with it", async () => {
    const draft = await forward();
    assert.deepEqual(draft.files!.map((f) => [f.filename, f.forwarded]), [["invoice.pdf", true], ["terms.pdf", true]]);
    const read = await t.server.draftFile(t.person, draft.id, draft.files![0]!.id);
    assert.deepEqual(Buffer.from(read.content), Buffer.from(bytes(100, 1)));
    const without = await t.server.removeDraftFile(t.person, draft.id, draft.files![1]!.id);
    assert.deepEqual(without.files!.map((f) => f.filename), ["invoice.pdf"]);
    await assert.rejects(t.server.draftFile(t.person, draft.id, draft.files![1]!.id), (e) => code(e) === "not_found");
    await t.server.addDraftFile(t.person, draft.id, { ...PDF, filename: "note.pdf", content: bytes(5) });
    await t.server.sendDraft(t.person, draft.id);
    const files = mailbox.sent[0]!.files!;
    assert.deepEqual(files.map((f) => [f.filename, f.contentId, f.content.length]), [["invoice.pdf", undefined, 100], ["logo.png", "logo@lumen.example", 20], ["note.pdf", undefined, 5]]);
    assert.match(mailbox.sent[0]!.html!, /src="cid:logo@lumen\.example"/);
  });

  test("one the mailbox won't hand over stops the send: nothing goes out without it", async () => {
    const draft = await forward();
    mailbox.fetchAttachment = () => { throw new Error("connection lost"); };
    const failed = await t.server.sendDraft(t.person, draft.id);
    assert.equal(failed.state, "failed");
    assert.match(failed.error!, /Couldn't read "invoice\.pdf" from the mailbox: connection lost/);
    assert.equal(mailbox.sent.length, 0);
  });
});

describe("over HTTP", () => {
  const call = (method: string, path: string, body?: string | Uint8Array, headers: Record<string, string> = {}, token = t.personToken) =>
    createApp(t.server, { scheduler: t.clock, log: t.host.log }).request(path, { method, headers: { authorization: `Bearer ${token}`, ...headers }, ...(body !== undefined && { body }) });

  test("a file is the body itself, its name in the query; reading it back is safe to open", async () => {
    const draft = await write();
    const added = await call("POST", `/v1/drafts/${draft.id}/files?name=${encodeURIComponent("Offer & März.html")}`, bytes(40), { "content-type": "text/html; charset=utf-8" });
    assert.equal(added.status, 200);
    const [file] = (await added.json() as Draft).files!;
    assert.deepEqual([file!.filename, file!.mimeType, file!.size], ["Offer & März.html", "text/html", 40]);
    const read = await call("GET", `/v1/drafts/${draft.id}/files/${file!.id}`);
    assert.deepEqual([read.headers.get("content-disposition")!.startsWith("attachment"), read.headers.get("content-security-policy"), read.headers.get("x-content-type-options")],
      [true, "sandbox; default-src 'none'", "nosniff"]);
    assert.equal((await read.arrayBuffer()).byteLength, 40);
    const removed = await call("DELETE", `/v1/drafts/${draft.id}/files/${file!.id}`);
    assert.deepEqual([removed.status, (await removed.json() as Draft).files], [200, []]);
  });

  test("a file over the limit is refused by its size before it is read, in words a person reads", async () => {
    await t.close();
    await open({ draftFileBytes: 1024 * 1024 });
    const draft = await write();
    const res = await call("POST", `/v1/drafts/${draft.id}/files?name=big.bin`, bytes(1024 * 1024 + 1), { "content-type": "application/octet-stream" });
    assert.deepEqual([res.status, await res.json()], [400, { error: { code: "invalid", message: "This file is too large to send: this server sends at most 1 MB of files with a mail" } }]);
    // Over the general limit of 2 MB, within the files' own: taken.
    await t.close();
    await open();
    const roomy = await write();
    assert.equal((await call("POST", `/v1/drafts/${roomy.id}/files?name=big.bin`, bytes(3 * 1024 * 1024), { "content-type": "application/octet-stream" })).status, 200);
  });

  test("sending takes no body, or how to send; taking back takes none", async () => {
    const draft = await write();
    const held = await call("POST", `/v1/drafts/${draft.id}/send`, JSON.stringify({ undoSeconds: 10 }), { "content-type": "application/json" });
    assert.equal((await held.json() as Draft).state, "queued");
    assert.equal((await (await call("POST", `/v1/drafts/${draft.id}/unsend`)).json() as Draft).state, "draft");
    assert.equal((await (await call("POST", `/v1/drafts/${draft.id}/send`)).json() as Draft).state, "sent");
  });
});

describe("whom to write to", () => {
  const ask = async (q?: string, inboxId?: string) => (await t.server.people(t.person, { ...(q !== undefined && { q }), ...(inboxId && { inboxId }) })).map((p) => p.email);

  test("by the start of a word of their name or their address: those written to first, never a stranger, a shop or a dead address", async () => {
    const say = (name: string, email: string, days: number) => t.receive(inbox, { from: { name, email }, subject: `From ${email}`, text: "Hi", date: at(-days * DAY) });
    const bo = await say("Bo Lindström", "bo@people.example", 1);
    await t.server.act(t.person, { threadIds: [bo.id], action: { kind: "allow_sender" } });
    await say("Bob Stranger", "bob@strangers.example", 1);
    const shop = await say("Boutique", "no-reply@boutique.example", 1);
    await t.server.act(t.person, { threadIds: [shop.id], action: { kind: "allow_sender" } });
    const blocked = await say("Boris", "boris@people.example", 1);
    await t.server.act(t.person, { threadIds: [blocked.id], action: { kind: "block_sender" } });
    const draft = await write({ to: [{ name: "Boglárka Kis", email: "bogi@people.example" }] });
    await t.server.sendDraft(t.person, draft.id);
    await t.sync(inbox);
    assert.deepEqual(await ask("bo"), ["bogi@people.example", "bo@people.example"]);
    assert.deepEqual(await ask("LINDSTROM"), ["bo@people.example"], "accents and case aside");
    assert.deepEqual(await ask("dana lum"), [KNOWN.email]);
    assert.deepEqual(await ask("indstr"), [], "the start of a word only");
    assert.deepEqual(await ask("100%_"), []);
    assert.equal((await ask())[0], "bogi@people.example", "nothing typed: those written to last");
    const people = await t.server.people(t.person, { q: "lind" });
    assert.deepEqual(people.map((p) => [p.name, p.lastAt]), [["Bo Lindström", at(-DAY).replace(".000", "")]]);
  });

  test("the inbox it goes out from comes first, then the others'; nobody blocked there; the person's own inboxes never; not for an agent", async () => {
    const other = await t.connect({ address: "shop@harbor.example", history: [{ ...historyFromKnown, from: { name: "Quay", email: "quay@people.example" } }] });
    assert.deepEqual(await ask(undefined, other.inbox.id), ["quay@people.example", KNOWN.email]);
    assert.deepEqual(await ask(undefined, inbox.id), [KNOWN.email, "quay@people.example"]);
    assert.deepEqual((await ask()).sort(), [KNOWN.email, "quay@people.example"].sort());
    assert.deepEqual(await ask("acme"), []);
    // Blocked by the company it goes out from, though another company knows them.
    const hello = await t.receive(inbox, { from: { name: "Quay", email: "quay@people.example" }, subject: "Hello", text: "Hi" });
    await t.server.act(t.person, { threadIds: [hello.id], action: { kind: "block_sender" } });
    assert.deepEqual([await ask("quay", inbox.id), await ask("quay", other.inbox.id)], [[], ["quay@people.example"]]);
    const agent = await t.agent([inbox.id]);
    await assert.rejects(t.server.people(agent.caller, {}), (e) => code(e) === "needs_person");
  });
});
