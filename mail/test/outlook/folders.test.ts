/** Outlook's folders: what each means, whatever it is called, and folders that come, move and go over time. */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { syncAll } from "../../src/testing/index.ts";
import { DAY, failure, held, HOUR, MINUTE, sentWhole, setup, subjects } from "./setup.ts";

describe("Outlook: what a folder means", () => {
  it("goes by Outlook's own folders, not by what they are called", async () => {
    const { fake, provider, deliver } = setup({
      folders: {
        inbox: "Posteingang",
        sentitems: "Gesendete Elemente",
        deleteditems: "Gelöschte Elemente",
        junkemail: "Junk-E-Mail",
        archive: "Archiv",
        drafts: "Entwürfe",
        conversationhistory: "Aufgezeichnete Unterhaltungen",
      },
    });
    // The person's own folders can be called what Outlook's are in another language.
    const inbox = fake.mailbox.addFolder("Inbox");
    const sent = fake.mailbox.addFolder("Sent Items");
    const mail = [
      ["in", "inbox"], ["sent", "sentitems"], ["deleted", "deleteditems"], ["junk", "junkemail"], ["archived", "archive"],
      ["a chat", "conversationhistory"], ["own in", inbox.id], ["own sent", sent.id],
    ] as const;
    for (const [subject, folder] of mail) await deliver(subject, { folder });
    const { view } = await syncAll(provider, null);
    const seen = Object.fromEntries([...view.values()].map(({ subject, outgoing, placement: { inInbox, trashed, spam } }) => {
      return [subject, [inInbox, outgoing, trashed, spam].map(Number).join("")];
    }));
    assert.deepEqual(seen, { in: "1000", sent: "0100", deleted: "0010", junk: "0001", archived: "0000", "own in": "0000", "own sent": "0000" });
  });

  it("a folder inside Deleted Items or Junk Email is what those are; one inside the Inbox or Sent Items is a folder of its own", async () => {
    const { fake, provider, deliver } = setup();
    const holders = ["deleteditems", "junkemail", "inbox", "sentitems", "archive"];
    for (const known of holders) {
      const inside = fake.mailbox.addFolder(`In ${known}`, fake.mailbox.known(known).id);
      const deeper = fake.mailbox.addFolder("Deeper", inside.id);
      await deliver(known, { folder: deeper.id });
    }
    const state = await syncAll(provider, null);
    const placement = (subject: string) => held(state, subject).placement;
    const elsewhere = [false, false, false];
    assert.deepEqual(
      holders.map((name) => [placement(name).trashed, placement(name).spam, placement(name).inInbox]),
      [[true, false, false], [false, true, false], elsewhere, elsewhere, elsewhere],
    );
    assert.equal(held(state, "sentitems").outgoing, false);
  });

  it("finds folders at every depth and past Graph's first page, and asks nothing of a search folder", async () => {
    const { fake, provider, deliver } = setup();
    let parent = fake.mailbox.addFolder("Level 0");
    for (let depth = 1; depth < 6; depth++) parent = fake.mailbox.addFolder(`Level ${depth}`, parent.id);
    const many = Array.from({ length: 130 }, (_, i) => fake.mailbox.addFolder(`Folder ${i}`));
    const search = fake.mailbox.addFolder("Unread Mail", null, { search: true });
    await deliver("Deep", { folder: parent.id });
    await deliver("Far down the list", { folder: many.at(-1)!.id });
    const state = await syncAll(provider, null);
    assert.deepEqual(subjects(state.view.values()).sort(), ["Deep", "Far down the list"]);
    assert.ok(!fake.requests.some(({ url }) => url.includes(search.id)));
    assert.ok(state.cursor.length < 200 * fake.mailbox.folders.size, `${state.cursor.length} characters for ${fake.mailbox.folders.size} folders`);
  });

  it("works in a mailbox without some of Outlook's own folders", async () => {
    const { provider, deliver } = setup({ folders: { archive: null, conversationhistory: null, outbox: null, conflicts: null, syncissues: null } });
    await deliver("Mail");
    const state = await syncAll(provider, null);
    assert.equal(state.view.size, 1);
  });
});

describe("Outlook: folders that change", () => {
  it("follows a folder made later, with what is in it", async () => {
    const { clock, fake, provider, deliver } = setup();
    const mail = await deliver("Mail", { age: 5 * DAY });
    let state = await syncAll(provider, null);
    const folder = fake.mailbox.addFolder("New folder");
    const inside = fake.mailbox.addFolder("Inside it", folder.id);
    fake.mailbox.move(mail, inside.id);
    const fresh = await deliver("Filed there", { folder: folder.id });
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.changed, state.unknownChanged], [[fresh.id], [mail.id], []]);
    clock.pass(HOUR);
    const later = await deliver("Later", { folder: inside.id });
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.changed], [[later.id], []]);
  });

  it("knows where a message went even before the folders are read again", async () => {
    const { clock, fake, provider, deliver } = setup({}, { folderRefreshMs: 5 * MINUTE });
    const mail = await deliver("Mail", { age: DAY });
    let state = await syncAll(provider, null);
    const bin = fake.mailbox.addFolder("Thrown away", fake.mailbox.known("deleteditems").id);
    fake.mailbox.move(mail, bin.id);
    clock.pass(MINUTE);
    state = await syncAll(provider, state);
    assert.deepEqual([state.changed, held(state, "Mail").placement.trashed], [[mail.id], true]);
  });

  it("a folder renamed, or moved into another, is the same folder: nothing is sent again", async () => {
    const { fake, provider, deliver } = setup();
    const [one, two] = [fake.mailbox.addFolder("One"), fake.mailbox.addFolder("Two")];
    await deliver("In one", { folder: one.id, age: DAY });
    let state = await syncAll(provider, null);
    one.name = "Another name";
    one.parent = two.id;
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.changed, state.removed, state.resets], [[], [], [], 0]);
    const fresh = await deliver("Fresh", { folder: one.id });
    state = await syncAll(provider, state);
    assert.deepEqual(state.upserted, [fresh.id]);
  });

  it("a folder thrown into Deleted Items takes its mail with it, and brings it back whole", async () => {
    const { fake, provider, deliver } = setup();
    const folder = fake.mailbox.addFolder("Clients");
    const mail = await deliver("Mail", { folder: folder.id, age: 5 * DAY });
    let state = await syncAll(provider, null);
    folder.parent = fake.mailbox.known("deleteditems").id;
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.changed, held(state, "Mail").placement.trashed, state.resets], [[], [mail.id], true, 0]);
    // One that arrives in it there is deleted mail the server doesn't keep; both come whole when the folder is back.
    const other = await deliver("Other", { folder: folder.id });
    state = await syncAll(provider, state);
    folder.parent = null;
    state = await syncAll(provider, state);
    assert.deepEqual(state.upserted.sort(), [mail.id, other.id].sort());
    assert.deepEqual([held(state, "Mail").placement.trashed, held(state, "Other").placement.trashed], [false, false]);
  });

  it("what comes back with a folder is only the window's mail", async () => {
    const { clock, fake, open, deliver } = setup();
    const folder = fake.mailbox.addFolder("Clients");
    await deliver("Long ago", { folder: folder.id, age: 90 * DAY });
    await deliver("Lately", { folder: folder.id, age: 5 * DAY });
    const provider = open({ since: new Date(clock.now() - 30 * DAY).toISOString() });
    let state = await syncAll(provider, null);
    folder.parent = fake.mailbox.known("deleteditems").id;
    state = await syncAll(provider, state);
    folder.parent = null;
    state = await syncAll(provider, state);
    assert.deepEqual(sentWhole(state), ["Lately"]);
    assert.deepEqual(subjects(state.view.values()), ["Lately"]);
  });

  it("a folder deleted for good drops the mail that was in it, and only that", async () => {
    const { fake, provider, deliver } = setup();
    const folder = fake.mailbox.addFolder("Clients");
    const nested = fake.mailbox.addFolder("Nested", folder.id);
    await deliver("In it", { folder: folder.id, age: DAY });
    await deliver("In the one inside", { folder: nested.id, age: DAY });
    await deliver("Elsewhere", { age: 5 * DAY });
    let state = await syncAll(provider, null);
    fake.mailbox.deleteFolder(folder.id);
    state = await syncAll(provider, state);
    assert.deepEqual([state.resets, state.dropped.length, subjects(state.view.values())], [1, 2, ["Elsewhere"]]);
    assert.deepEqual(state.upserted, []);
    state = await syncAll(provider, state);
    assert.equal(state.resets, 0);
  });

  it("a folder deleted in the middle of the first sync, or of a visit, holds nothing up", async () => {
    const { fake, open, deliver } = setup();
    const first = fake.mailbox.addFolder("First");
    await deliver("In the first", { folder: first.id });
    await deliver("Mail");
    // Between reading the folders and asking what is in them.
    fake.before(/messages\/delta/, () => fake.mailbox.deleteFolder(first.id));
    let state = await syncAll(open(), null);
    assert.deepEqual(subjects(state.view.values()), ["Mail"]);
    const second = fake.mailbox.addFolder("Second");
    await deliver("In the second", { folder: second.id });
    state = await syncAll(open(), state);
    fake.before(/messages\/delta/, () => fake.mailbox.deleteFolder(second.id));
    await deliver("Fresh");
    state = await syncAll(open({ folderRefreshMs: 5 * MINUTE }), state);
    assert.deepEqual(sentWhole(state), ["Fresh"]);
    // The folders are read again before the next visit, though it is too soon for that otherwise.
    state = await syncAll(open({ folderRefreshMs: 5 * MINUTE }), state);
    assert.deepEqual([subjects(state.view.values()).sort(), state.dropped.length], [["Fresh", "Mail"], 1]);
  });

  it("a folder deleted while the folders are read isn't taken for a problem", async () => {
    const { fake, provider, deliver } = setup();
    const folder = fake.mailbox.addFolder("Clients");
    fake.mailbox.addFolder("Inside", folder.id);
    await deliver("Mail");
    fake.before(/childFolders/, () => fake.mailbox.deleteFolder(folder.id));
    assert.deepEqual(subjects((await syncAll(provider, null)).view.values()), ["Mail"]);
  });

  it("an answer that lists no folder at all is a failure, not an empty mailbox", async () => {
    const { fake, open, deliver } = setup();
    await deliver("Mail");
    const state = await syncAll(open(), null);
    const empty = open({ fetch: async (url, init) => (/mailFolders\?/.test(url) || String(init.body).includes("mailFolders?") ? emptied(await fake.fetch(url, init)) : fake.fetch(url, init)) });
    assert.match((await failure(empty.sync(state.cursor))).message, /listed no folders/);
  });
});

/** The answer with every list of folders in it empty. */
async function emptied(response: Response): Promise<Response> {
  const text = await response.text();
  const strip = (value: unknown): unknown => {
    if (Array.isArray(value)) return value.map(strip);
    if (value === null || typeof value !== "object") return value;
    const object = value as Record<string, unknown>;
    if (Array.isArray(object.value) && object.value.some((one) => "totalItemCount" in (one as object))) return { ...object, value: [] };
    return Object.fromEntries(Object.entries(object).map(([name, one]) => [name, strip(one)]));
  };
  return Response.json(strip(JSON.parse(text)));
}
