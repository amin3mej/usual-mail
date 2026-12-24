// Outlook keeps each message in one folder, which may be the person's own filing, so a conversation's mail doesn't move
// together as in Gmail (docs/contract-sync.md, "Outlook"; sync/folders.ts): connecting, sorting and a new reply move
// nothing; done moves what is in the Inbox; undoing brings back exactly that; trash and its undo put each mail back in its
// folder; and a mail the person moves in Outlook moves alone. The real server and provider against the fake of Graph.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { createOutlookProvider } from "@usualmail/mail";
import { FakeGraph, type FakeFolder, type FakeMessage } from "@usualmail/mail/testing";
import { rawMail } from "./e2e/imap-server.ts";
import { DAY, HOUR, startWorld, type Json, type World } from "./e2e/world.ts";

const ADDRESS = "ana@contoso.example";
const DANA = "Dana Whitfield <dana@lumen.example>";
let fake: FakeGraph;
let w: World;
let projects: FakeFolder;
/** The conversation's mail, oldest first. */
let mails: FakeMessage[];
let inbox: Json;
let next = 0;

beforeEach(async () => {
  w = await startWorld({ outlook: (credentials, options) => createOutlookProvider(credentials, { ...options, fetch: (url, init) => fake.fetch(url, init) }) });
  fake = new FakeGraph({ address: ADDRESS, now: () => w.clock.now() });
  projects = fake.mailbox.addFolder("Projects");
  mails = [];
});
afterEach(async () => {
  await w.close();
  assert.deepEqual(w.errors, [], "nothing went wrong in the background");
});

/** Another mail of the one conversation, `hoursAgo`, in a folder. */
async function mail(folder: string, hoursAgo: number): Promise<FakeMessage> {
  const at = w.clock.now() - hoursAgo * HOUR;
  const first = mails[0];
  const raw = rawMail({
    from: DANA, to: ADDRESS, subject: first ? "Re: Site survey" : "Site survey", messageId: `survey-${++next}@folders.example`, date: new Date(at),
    body: `Survey, part ${next}`, ...(first && { inReplyTo: first.messageId.slice(1, -1) }),
  });
  const added = await fake.deliver(raw, { folder, received: at, created: at, ...(first && { conversationId: first.conversationId }) });
  mails.push(added);
  return added;
}

/** The mailbox as it was before: the oldest mail filed in Projects, the next archived, the newest in the Inbox. */
async function connect(folders = ["Projects", "archive", "inbox"]): Promise<Json> {
  for (const [index, folder] of folders.entries()) await mail(folder, 10 * (folders.length - index));
  inbox = await w.ok("POST", "/v1/inboxes", { body: { name: "Contoso", color: "#277A40", provider: "outlook", credentials: fake.credentials, trust: "act_with_undo" } });
  await w.idle();
  const found = await survey();
  assert.equal(found.messageCount, folders.length, "one conversation");
  return found;
}

const survey = () => w.thread("Site survey");
/** The folder of each mail of the conversation, oldest first. */
const where = () => mails.map((m) => (fake.mailbox.find(m.id) ? fake.mailbox.folder(m.folder).name : "gone"));
const move = (message: FakeMessage, folder: string) => fake.mailbox.move(message, fake.mailbox.folder(folder).id);

async function act(action: Json): Promise<Json> {
  const done = await w.ok("POST", "/v1/actions", { body: { threadIds: [(await survey()).id], action } });
  await w.idle();
  return done;
}

async function undo(done: Json): Promise<void> {
  await w.ok("POST", `/v1/actions/${done.records[0].id}/undo`);
  await w.idle();
}

describe("Outlook's folders: what the server leaves alone", () => {
  test("connecting, sorting, a stack, a snooze and reading move nothing; the older mail stays where it was filed", async () => {
    const thread = await connect();
    assert.deepEqual([thread.done, where()], [false, ["Projects", "Archive", "Inbox"]]);
    for (const action of [
      { kind: "categorize", category: "receipt" }, { kind: "categorize", category: "conversation" }, { kind: "stack", stack: "reply_later" }, { kind: "unstack" },
      { kind: "come_back", at: new Date(w.clock.now() + HOUR).toISOString() }, { kind: "cancel_come_back" }, { kind: "read" },
    ]) {
      await act(action);
      assert.deepEqual(where(), ["Projects", "Archive", "Inbox"], JSON.stringify(action));
    }
    await w.sync(inbox.id);
    assert.deepEqual([(await survey()).done, where()], [false, ["Projects", "Archive", "Inbox"]]);
  });

  test("done moves what is in the Inbox; undone, exactly that comes back, however many", async () => {
    await connect(["Projects", "archive", "inbox", "inbox"]);
    const done = await act({ kind: "done" });
    assert.deepEqual(where(), ["Projects", "Archive", "Archive", "Archive"]);
    await w.sync(inbox.id);
    await undo(done);
    assert.deepEqual(where(), ["Projects", "Archive", "Inbox", "Inbox"]);
    await w.sync(inbox.id);
    assert.equal((await survey()).done, false);
  });

  test("a new reply brings the conversation back here, and only itself is in the Inbox there", async () => {
    await connect();
    await act({ kind: "done" });
    await w.sync(inbox.id);
    await mail("inbox", 0);
    await w.sync(inbox.id);
    assert.deepEqual([(await survey()).done, where()], [false, ["Projects", "Archive", "Archive", "Inbox"]]);
    const done = await act({ kind: "done" });
    assert.deepEqual(where(), ["Projects", "Archive", "Archive", "Archive"]);
    await undo(done);
    assert.deepEqual(where(), ["Projects", "Archive", "Archive", "Inbox"], "only what this done took out");
  });

  test("a mail filed in Outlook and brought back here is its newest, and goes back to its folder when it is done", async () => {
    await connect(["Projects", "Projects"]);
    assert.equal((await survey()).done, true, "filed before connecting: done");
    await act({ kind: "stack", stack: "reply_later" });
    assert.deepEqual(where(), ["Projects", "Inbox"]);
    await w.sync(inbox.id);
    assert.equal((await survey()).stack, "reply_later");
    await act({ kind: "done" });
    assert.deepEqual(where(), ["Projects", "Projects"], "not the Archive: where the person had filed it");
    await w.sync(inbox.id);
    assert.equal((await survey()).done, true);
  });

  test("trash takes all of the conversation, and its undo puts each mail back where it was", async () => {
    await connect(["Projects", "archive", "inbox", "inbox"]);
    const trashed = await act({ kind: "trash" });
    assert.deepEqual(where(), ["Deleted Items", "Deleted Items", "Deleted Items", "Deleted Items"]);
    await w.sync(inbox.id);
    await undo(trashed);
    assert.deepEqual(where(), ["Projects", "Archive", "Inbox", "Inbox"]);
    await w.sync(inbox.id);
    const back = await survey();
    assert.deepEqual([back.trashed ?? false, back.done], [false, false]);
    // From done: the same, and undoing the done afterwards still knows what it took out.
    const done = await act({ kind: "done" });
    const again = await act({ kind: "trash" });
    await w.sync(inbox.id);
    await undo(again);
    assert.deepEqual(where(), ["Projects", "Archive", "Archive", "Archive"]);
    await undo(done);
    assert.deepEqual(where(), ["Projects", "Archive", "Inbox", "Inbox"]);
  });
});

describe("Outlook's folders: what the person does there", () => {
  test("one mail archived or filed there leaves the others; the conversation is done once none is in the Inbox", async () => {
    await connect(["inbox", "inbox", "inbox"]);
    move(mails[0]!, "Projects");
    // Known as a folder of theirs once the folders are read again.
    w.clock.advance(6 * 60_000);
    await w.sync(inbox.id);
    assert.deepEqual([(await survey()).done, where()], [false, ["Projects", "Inbox", "Inbox"]]);
    await act({ kind: "stack", stack: "set_aside" });
    move(mails[2]!, "archive");
    await w.sync(inbox.id);
    const still = await survey();
    assert.deepEqual([still.done, still.stack, where()], [false, "set_aside", ["Projects", "Inbox", "Archive"]]);
    move(mails[1]!, "archive");
    await w.sync(inbox.id);
    const done = await survey();
    assert.deepEqual([done.done, done.stack ?? null, where()], [true, null, ["Projects", "Archive", "Archive"]]);
    await act({ kind: "not_done" });
    assert.deepEqual(where(), ["Projects", "Archive", "Inbox"], "brought back here: its newest");
  });

  test("one mail moved back into the Inbox there comes alone, whatever done here had taken out", async () => {
    await connect(["inbox", "inbox"]);
    await act({ kind: "done" });
    await w.sync(inbox.id);
    move(mails[0]!, "inbox");
    await w.sync(inbox.id);
    assert.deepEqual([(await survey()).done, where()], [false, ["Inbox", "Archive"]]);
    // The whole conversation at once.
    await act({ kind: "done" });
    await w.sync(inbox.id);
    for (const message of mails) move(message, "inbox");
    await w.sync(inbox.id);
    assert.deepEqual([(await survey()).done, where()], [false, ["Inbox", "Inbox"]]);
  });

  test("the last mail in the Inbox deleted there, into the trash or for good: the conversation is done, the rest stays", async () => {
    await connect(["Projects", "inbox", "inbox"]);
    move(mails[2]!, "deleteditems");
    await w.sync(inbox.id);
    assert.deepEqual([(await survey()).done, where()], [false, ["Projects", "Inbox", "Deleted Items"]]);
    fake.mailbox.remove(mails[1]!);
    await w.sync(inbox.id);
    const left = await survey();
    assert.deepEqual([left.done, left.trashed ?? false, where()], [true, false, ["Projects", "gone", "Deleted Items"]]);
    await mail("inbox", 0);
    await w.sync(inbox.id);
    move(mails[3]!, "deleteditems");
    await w.sync(inbox.id);
    assert.deepEqual([(await survey()).done, where()], [true, ["Projects", "gone", "Deleted Items", "Deleted Items"]]);
    await act({ kind: "not_done" });
    assert.deepEqual(where(), ["Inbox", "gone", "Deleted Items", "Deleted Items"], "its newest that wasn't deleted");
  });

  test("where the person moved a mail since counts, not where the server had it", async () => {
    await connect(["inbox", "inbox"]);
    await act({ kind: "done" });
    // Deleted there, then taken out into a folder of theirs.
    move(mails[0]!, "deleteditems");
    await w.sync(inbox.id);
    move(mails[0]!, "Projects");
    w.clock.advance(6 * 60_000);
    await w.sync(inbox.id);
    await act({ kind: "not_done" });
    assert.deepEqual(where(), ["Projects", "Inbox"]);
    // Brought in here from a folder, archived there, back there: a mail in the Inbox like any other.
    await act({ kind: "done" });
    move(mails[1]!, "Projects");
    await w.sync(inbox.id);
    await act({ kind: "not_done" });
    move(mails[1]!, "archive");
    await w.sync(inbox.id);
    move(mails[1]!, "inbox");
    await w.sync(inbox.id);
    await act({ kind: "done" });
    assert.deepEqual(where(), ["Projects", "Archive"]);
  });

  test("a trashed conversation: one mail taken out there comes alone, all of them come together", async () => {
    await connect(["inbox", "inbox", "inbox"]);
    await act({ kind: "trash" });
    await w.sync(inbox.id);
    move(mails[1]!, "inbox");
    await w.sync(inbox.id);
    let now = await survey();
    assert.deepEqual([now.trashed ?? false, now.done, where()], [false, false, ["Deleted Items", "Inbox", "Deleted Items"]]);
    await act({ kind: "trash" });
    await w.sync(inbox.id);
    for (const message of mails) move(message, "inbox");
    await w.sync(inbox.id);
    now = await survey();
    assert.deepEqual([now.trashed ?? false, now.done, where()], [false, false, ["Inbox", "Inbox", "Inbox"]]);
  });

  test("a mail moved on in Outlook after done here isn't fetched back from where the person put it by a new reply", async () => {
    await connect(["inbox", "inbox"]);
    await act({ kind: "done" });
    move(mails[0]!, "Projects");
    w.clock.advance(6 * 60_000);
    await w.sync(inbox.id);
    await mail("inbox", 0);
    await w.sync(inbox.id);
    assert.deepEqual([(await survey()).done, where()], [false, ["Projects", "Archive", "Inbox"]]);
    w.clock.advance(DAY);
    await w.sync(inbox.id);
    assert.deepEqual(where(), ["Projects", "Archive", "Inbox"]);
  });
});
