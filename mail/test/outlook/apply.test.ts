/** Writing back to Outlook: categories beside the folder, moves only where the server asks for one, and what fails. */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import type { ProviderOp } from "@usualmail/core";
import { syncAll, type FakeGraph, type FakeMessage } from "../../src/testing/index.ts";
import { DAY, HOUR, setup } from "./setup.ts";

const PLAIN = { category: null, screened: false } as const;

function place(message: FakeMessage, inInbox: boolean, more: Partial<Extract<ProviderOp, { op: "place" }>> = {}): ProviderOp {
  return { op: "place", ref: message.id, inInbox, ...PLAIN, ...more };
}

function untrash(message: FakeMessage, inInbox: boolean): ProviderOp {
  return { op: "untrash", ref: message.id, inInbox, ...PLAIN };
}

/** What the folder a message is in is called. */
function folderOf(fake: FakeGraph, message: FakeMessage): string {
  return fake.mailbox.folders.get(message.folder)!.name;
}

/** What was written to messages since the last look: updates with their body, and moves. */
function writes(fake: FakeGraph): string[] {
  return fake.taken()
    .filter(({ method, url }) => method !== "GET" && url.startsWith("/me/messages/"))
    .map(({ method, url, body }) => (method === "PATCH" ? body : `${method} ${url.split("/").at(-1)}`));
}

describe("Outlook: categories are the labels", () => {
  it("ours are put beside the person's, which keep their order, and taken off again", async () => {
    const { fake, provider, deliver } = setup();
    const message = await deliver("Your order", { categories: ["Red category", "Clients"] });
    const [first] = await provider.apply([place(message, true, { category: "receipt", stack: "reply_later", snoozed: true, task: true })]);
    assert.deepEqual(first, { ok: true, ref: message.id });
    assert.deepEqual(message.categories, ["Red category", "Clients", "Usual Mail/Receipts", "Usual Mail/Reply Later", "Usual Mail/Snoozed", "Usual Mail/Tasks"]);
    await provider.apply([place(message, true, { category: "invoice", screened: true })]);
    assert.deepEqual(message.categories, ["Red category", "Clients", "Usual Mail/Invoices", "Usual Mail/Screening"]);
    await provider.apply([place(message, true)]);
    assert.deepEqual(message.categories, ["Red category", "Clients"]);
    assert.equal(folderOf(fake, message), "Inbox");
  });

  it("nothing is written that is there already, whatever its case, and nothing moved that is in its place", async () => {
    const { fake, provider, deliver } = setup();
    const message = await deliver("Your order", { categories: ["usual mail/RECEIPTS"], isRead: true });
    fake.taken();
    assert.deepEqual(await provider.apply([place(message, true, { category: "receipt" })]), [{ ok: true, ref: message.id }]);
    assert.deepEqual(writes(fake), []);
    assert.deepEqual(message.categories, ["usual mail/RECEIPTS"]);
  });

  it("takes other names for them, and then leaves ours of before alone as the person's", async () => {
    const { open, deliver } = setup();
    const message = await deliver("Weekly news", { categories: ["Usual Mail/Newsletters"] });
    await open({ names: { newsletter: "Post/Rundbriefe" } }).apply([place(message, true, { category: "newsletter" })]);
    assert.deepEqual(message.categories, ["Usual Mail/Newsletters", "Post/Rundbriefe"]);
  });
});

describe("Outlook: which moves are made", () => {
  it("out of the inbox is the Archive and back is the Inbox, under the same ref", async () => {
    const { fake, provider, deliver } = setup();
    const message = await deliver("Lunch?");
    assert.deepEqual(await provider.apply([place(message, false)]), [{ ok: true, ref: message.id }]);
    assert.equal(folderOf(fake, message), "Archive");
    assert.deepEqual(await provider.apply([place(message, true)]), [{ ok: true, ref: message.id, from: fake.mailbox.known("archive").id }]);
    assert.equal(folderOf(fake, message), "Inbox");
  });

  it("a message the person filed stays in its folder, labelled, until the inbox is asked for", async () => {
    const { fake, provider, deliver } = setup();
    // A folder inside the Inbox isn't the inbox either.
    const inside = fake.mailbox.addFolder("Projects", fake.mailbox.known("inbox").id);
    const message = await deliver("Plans", { folder: inside.id });
    await provider.apply([place(message, false, { category: "newsletter" })]);
    assert.deepEqual([folderOf(fake, message), message.categories], ["Projects", ["Usual Mail/Newsletters"]]);
    await provider.apply([place(message, true)]);
    assert.deepEqual([folderOf(fake, message), message.categories], ["Inbox", []]);
  });

  it("keepInbox leaves the folder alone wherever the person has put the message since", async () => {
    const { fake, provider, deliver } = setup();
    for (const folder of ["inbox", "archive", "junkemail", "deleteditems", "sentitems"]) {
      const message = await deliver(`In ${folder}`, { folder });
      for (const inInbox of [true, false]) {
        await provider.apply([place(message, inInbox, { category: inInbox ? "receipt" : "invoice", keepInbox: true })]);
        assert.deepEqual([message.folder, message.categories], [fake.mailbox.known(folder).id, [inInbox ? "Usual Mail/Receipts" : "Usual Mail/Invoices"]], folder);
      }
    }
  });

  it("mail in Junk Email is taken out by a place: into the Inbox, or the Archive", async () => {
    const { fake, provider, deliver } = setup();
    const [wanted, filed] = [await deliver("Wanted", { folder: "junkemail" }), await deliver("Filed", { folder: "junkemail" })];
    await provider.apply([place(wanted, true), place(filed, false)]);
    assert.deepEqual([folderOf(fake, wanted), folderOf(fake, filed)], ["Inbox", "Archive"]);
  });

  it("a place only labels what is deleted or was sent; trash and untrash move what they name", async () => {
    const { fake, provider, deliver } = setup();
    const [deleted, sent] = [await deliver("Deleted", { folder: "deleteditems" }), await deliver("Sent", { folder: "sentitems" })];
    for (const inInbox of [true, false]) await provider.apply([place(deleted, inInbox, { category: "receipt" }), place(sent, inInbox, { category: "receipt" })]);
    assert.deepEqual([folderOf(fake, deleted), deleted.categories], ["Deleted Items", ["Usual Mail/Receipts"]]);
    assert.deepEqual([folderOf(fake, sent), sent.categories], ["Sent Items", ["Usual Mail/Receipts"]]);

    const message = await deliver("Lunch?");
    await provider.apply([{ op: "trash", ref: message.id }]);
    assert.equal(folderOf(fake, message), "Deleted Items");
    await provider.apply([untrash(message, false)]);
    assert.equal(folderOf(fake, message), "Archive");
    await provider.apply([{ op: "trash", ref: message.id }]);
    await provider.apply([untrash(message, true)]);
    assert.equal(folderOf(fake, message), "Inbox");
  });

  it("a folder inside Deleted Items holds deleted mail: trash leaves it there, untrash takes it out", async () => {
    const { fake, provider, deliver } = setup();
    const thrownAway = fake.mailbox.addFolder("Old project", fake.mailbox.known("deleteditems").id);
    const message = await deliver("Plans", { folder: thrownAway.id });
    await provider.apply([{ op: "trash", ref: message.id }]);
    assert.equal(folderOf(fake, message), "Old project");
    await provider.apply([untrash(message, false)]);
    assert.equal(folderOf(fake, message), "Archive");
  });

  it("says which folder of the person's it took a message from, and puts it back there", async () => {
    const { fake, provider, deliver } = setup();
    const projects = fake.mailbox.addFolder("Projects");
    const [filed, fresh] = [await deliver("Plans", { folder: projects.id }), await deliver("Lunch?")];
    const archive = fake.mailbox.known("archive").id;
    // Into the inbox and out again, each result with what the next op needs.
    assert.deepEqual(await provider.apply([place(filed, true)]), [{ ok: true, ref: filed.id, from: projects.id }]);
    assert.deepEqual(await provider.apply([place(filed, false, { folder: projects.id }), place(fresh, false)]), [{ ok: true, ref: filed.id }, { ok: true, ref: fresh.id }]);
    assert.deepEqual([folderOf(fake, filed), folderOf(fake, fresh)], ["Projects", "Archive"]);
    // Into the trash and out again.
    const deleted = await provider.apply([{ op: "trash", ref: filed.id }, { op: "trash", ref: fresh.id }]);
    assert.deepEqual(deleted.map(({ from }) => from), [projects.id, archive]);
    const restored = await provider.apply([{ op: "untrash", ref: filed.id, inInbox: false, folder: projects.id, ...PLAIN }, { op: "untrash", ref: fresh.id, inInbox: true, folder: archive, ...PLAIN }]);
    assert.ok(restored.every(({ ok, from }) => ok && from === undefined), "nothing is remembered of the inbox, the trash or spam");
    assert.deepEqual([folderOf(fake, filed), folderOf(fake, fresh)], ["Projects", "Inbox"]);
  });

  it("a folder deleted since, thrown away, or never one for filed mail is the Archive instead", async () => {
    const { fake, provider, deliver } = setup();
    const [gone, thrownAway] = [fake.mailbox.addFolder("Gone"), fake.mailbox.addFolder("Thrown away")];
    await provider.sync(null, { limit: 1 });
    fake.mailbox.deleteFolder(gone.id);
    thrownAway.parent = fake.mailbox.known("deleteditems").id;
    const folders = [gone.id, thrownAway.id, fake.mailbox.known("junkemail").id, fake.mailbox.known("drafts").id, "made-up"];
    const messages: FakeMessage[] = [];
    for (const [index] of folders.entries()) messages.push(await deliver(`Mail ${index}`));
    // The folders are read again for it: the list may be from before.
    const results = await provider.apply(messages.map((message, index) => place(message, false, { folder: folders[index]! })));
    assert.deepEqual(results, messages.map(({ id }) => ({ ok: true, ref: id })));
    assert.deepEqual(messages.map((message) => folderOf(fake, message)), folders.map(() => "Archive"));
  });

  it("several ops for one message come to one update and at most one move, each op with its result", async () => {
    const { fake, provider, deliver } = setup();
    const [message, back] = [await deliver("Lunch?"), await deliver("There and back")];
    fake.taken();
    const results = await provider.apply([
      { op: "seen", ref: message.id, seen: true },
      { op: "trash", ref: back.id },
      place(message, true, { category: "receipt" }),
      place(message, false, { category: "invoice" }),
      untrash(back, true),
    ]);
    assert.deepEqual(results.map(({ ok, ref }) => [ok, ref]), [[true, message.id], [true, back.id], [true, message.id], [true, message.id], [true, back.id]]);
    assert.deepEqual([message.isRead, message.categories, folderOf(fake, message), folderOf(fake, back)], [true, ["Usual Mail/Invoices"], "Archive", "Inbox"]);
    assert.deepEqual(writes(fake), [JSON.stringify({ isRead: true, categories: ["Usual Mail/Invoices"] }), "POST move"]);
  });

  it("reading and unreading asks nothing first, twenty messages a request", async () => {
    const { fake, provider, deliver } = setup();
    const messages: FakeMessage[] = [];
    for (let i = 0; i < 45; i++) messages.push(await deliver(`Mail ${i}`));
    await provider.sync(null, { limit: 1 });
    fake.taken();
    const results = await provider.apply(messages.map(({ id }) => ({ op: "seen", ref: id, seen: true })));
    assert.ok(results.every(({ ok }) => ok) && messages.every(({ isRead }) => isRead));
    const taken = fake.taken();
    assert.equal(taken.filter(({ part }) => !part).length, 3);
    assert.ok(taken.filter(({ part }) => part).every(({ method }) => method === "PATCH"));
  });
});

describe("Outlook: the archive", () => {
  it("is found by what Outlook knows it as, whatever it is called", async () => {
    const { fake, provider, deliver } = setup({ folders: { archive: "Archiv" } });
    const message = await deliver("Lunch?");
    await provider.apply([place(message, false)]);
    assert.equal(message.folder, fake.mailbox.known("archive").id);
  });

  it("is made once in a mailbox that has none, and only when something goes there", async () => {
    const { fake, open, deliver } = setup({ folders: { archive: null } });
    const named = () => fake.mailbox.children(null).filter(({ name }) => name === "Archive");
    const [first, second, third] = [await deliver("One"), await deliver("Two"), await deliver("Three")];
    const provider = open();
    await provider.apply([place(first, true, { category: "receipt" })]);
    assert.equal(named().length, 0);
    await provider.apply([place(first, false), place(second, false)]);
    assert.equal(named().length, 1);
    assert.deepEqual([first.folder, second.folder], [named()[0]!.id, named()[0]!.id]);
    // Another provider for this mailbox finds the one there is, and doesn't ask for a second.
    await open().apply([place(third, false)]);
    assert.deepEqual([named().length, third.folder], [1, named()[0]!.id]);
    assert.equal(fake.taken().filter(({ method, url }) => method === "POST" && url === "/me/mailFolders").length, 1);
  });

  it("made by another app in the same moment, theirs is used", async () => {
    const { fake, provider, deliver } = setup({ folders: { archive: null } });
    const message = await deliver("Lunch?");
    fake.before(/^POST \/me\/mailFolders$/, () => void fake.mailbox.addFolder("Archive"));
    assert.deepEqual(await provider.apply([place(message, false)]), [{ ok: true, ref: message.id }]);
    assert.equal(folderOf(fake, message), "Archive");
    assert.equal(fake.mailbox.children(null).filter(({ name }) => name === "Archive").length, 1);
  });

  it("that can't be made fails only what would go there, and says why", async () => {
    const { fake, provider, deliver } = setup({ folders: { archive: null } });
    const [filed, labelled, deleted] = [await deliver("Filed"), await deliver("Labelled"), await deliver("Deleted")];
    fake.failNext(9, { match: /^POST \/me\/mailFolders$/, status: 403, code: "ErrorAccessDenied" });
    const results = await provider.apply([place(filed, false, { category: "receipt" }), place(labelled, true, { category: "receipt" }), { op: "trash", ref: deleted.id }]);
    assert.deepEqual(results.map(({ ok }) => ok), [false, true, true]);
    assert.doesNotMatch(results[0]!.error!, /microsoft-words/);
    assert.ok(results[0]!.error!.length > 10);
    // Nothing of it is written, so the server asks for all of it again.
    assert.deepEqual([folderOf(fake, filed), filed.categories, labelled.categories, folderOf(fake, deleted)], ["Inbox", [], ["Usual Mail/Receipts"], "Deleted Items"]);
  });

  it("removed by the person since, it is made again", async () => {
    const { fake, provider, deliver } = setup();
    const [first, second] = [await deliver("One"), await deliver("Two")];
    await provider.apply([place(first, false)]);
    const own = fake.mailbox.known("archive");
    fake.mailbox.deleteFolder(own.id);
    assert.deepEqual(await provider.apply([place(second, false)]), [{ ok: true, ref: second.id }]);
    assert.equal(folderOf(fake, second), "Archive");
    assert.notEqual(second.folder, own.id);
  });
});

describe("Outlook: changes that can't be written, or not at once", () => {
  it("a message that is gone fails alone, in its place among the results", async () => {
    const { fake, provider, deliver } = setup();
    const [first, gone, last] = [await deliver("First"), await deliver("Gone"), await deliver("Last")];
    fake.mailbox.remove(gone);
    const results = await provider.apply([place(first, true, { category: "receipt" }), place(gone, false), { op: "seen", ref: gone.id, seen: true }, { op: "seen", ref: last.id, seen: true }]);
    const missing = { ok: false, error: "Outlook no longer has this message." };
    assert.deepEqual(results, [{ ok: true, ref: first.id }, missing, missing, { ok: true, ref: last.id }]);
  });

  it("changed by the person in the same moment, it is worked out again from how it is now", async () => {
    for (const status of [409, 412]) {
      const { fake, provider, deliver } = setup();
      const message = await deliver("Lunch?", { categories: ["Red category"] });
      fake.before(/^PATCH/, () => fake.mailbox.setCategories(message, ["Blue category"]));
      fake.failNext(1, { match: /^PATCH/, status, code: "ErrorIrresolvableConflict" });
      assert.deepEqual(await provider.apply([place(message, false, { category: "receipt" })]), [{ ok: true, ref: message.id }]);
      assert.deepEqual([message.categories, folderOf(fake, message)], [["Blue category", "Usual Mail/Receipts"], "Archive"]);
      // Twice in a row it is left, and said.
      fake.failNext(2, { match: /^PATCH/, status, code: "ErrorIrresolvableConflict" });
      const [failed] = await provider.apply([place(message, false)]);
      assert.equal(failed!.ok, false);
      assert.doesNotMatch(failed!.error!, /microsoft-words/);
    }
  });

  it("a message moved into a folder that isn't synced can still be brought into the inbox", async () => {
    const { fake, provider, deliver } = setup();
    const hidden = fake.mailbox.addFolder("Hidden", null, { hidden: true });
    const message = await deliver("Lunch?");
    fake.mailbox.move(message, hidden.id);
    await provider.apply([place(message, false, { category: "receipt" })]);
    assert.deepEqual([folderOf(fake, message), message.categories], ["Hidden", ["Usual Mail/Receipts"]]);
    await provider.apply([place(message, true)]);
    assert.equal(folderOf(fake, message), "Inbox");
  });

  it("when Microsoft can't be reached, what was written counts, and the rest fails with words for a person", async () => {
    const { fake, open, deliver } = setup();
    const provider = open({ maxRetries: 1 });
    const messages: FakeMessage[] = [];
    for (let i = 0; i < 25; i++) messages.push(await deliver(`Mail ${i}`));
    await provider.sync(null, { limit: 1 });
    // The first batch of twenty goes through, then nothing does.
    let batches = 0;
    fake.before(/\$batch/, () => fake.before(/\$batch/, () => {
      batches++;
      fake.failNext(50, { drop: "never" });
    }));
    const results = await provider.apply(messages.map(({ id }) => ({ op: "seen", ref: id, seen: true })));
    assert.equal(batches, 1);
    assert.equal(results.length, 25);
    const failed = results.filter(({ ok }) => !ok);
    assert.ok(failed.length > 0);
    for (const { error } of failed) assert.match(error!, /Microsoft|Outlook/);
    for (const { error } of failed) assert.doesNotMatch(error!, /fetch failed|https?:|secret/);
    // Said to have failed or not, asking again puts everything right.
    fake.clearFaults();
    assert.ok((await provider.apply(messages.map(({ id }) => ({ op: "seen", ref: id, seen: true })))).every(({ ok }) => ok));
    assert.ok(messages.every(({ isRead }) => isRead));
  });

  it("each twenty is done with before the next: what was moved counts, and what is changed meanwhile stays", async () => {
    const { fake, open, deliver } = setup();
    const messages: FakeMessage[] = [];
    for (let i = 0; i < 45; i++) messages.push(await deliver(`Mail ${i}`));
    let moves = 0;
    const provider = open({
      maxRetries: 1,
      fetch: async (input, init) => {
        const moving = /\/move"/.test(String(init?.body));
        if (moving && ++moves === 2) messages[44]!.categories = ["Clients"];
        if (moving && moves > 2) throw Object.assign(new TypeError("fetch failed"), { cause: { code: "ECONNRESET" } });
        return fake.fetch(input, init);
      },
    });
    const results = await provider.apply(messages.map((message) => place(message, false, { category: "newsletter" })));
    assert.deepEqual(results.map(({ ok }) => ok), messages.map((_, i) => i < 40));
    assert.deepEqual(messages.map((message) => folderOf(fake, message)), messages.map((_, i) => (i < 40 ? "Archive" : "Inbox")));
    assert.deepEqual(messages[44]!.categories, ["Clients", "Usual Mail/Newsletters"], "set by somebody in Outlook while the first ones moved");
  });

  it("one that Microsoft asks to wait for is waited for, alone", async () => {
    const { clock, fake, provider, deliver } = setup();
    const [first, second] = [await deliver("First"), await deliver("Second")];
    await provider.sync(null, { limit: 1 });
    fake.failNext(1, { match: /^PATCH/, status: 429, code: "ApplicationThrottled", retryAfter: 7 });
    fake.taken();
    const results = await provider.apply([{ op: "seen", ref: first.id, seen: true }, { op: "seen", ref: second.id, seen: true }]);
    assert.deepEqual(results.map(({ ok }) => ok), [true, true]);
    assert.ok(clock.waits.some((ms) => ms >= 7000));
    assert.equal(fake.taken().filter(({ method }) => method === "PATCH").length, 3);
  });

  it("does nothing for nothing", async () => {
    const { fake, provider } = setup();
    assert.deepEqual(await provider.apply([]), []);
    assert.equal(fake.taken().length, 0);
  });
});

describe("Outlook: what a sync says after a write", () => {
  it("our own changes come back as changes, under the refs the server has, and then no more", async () => {
    const { clock, provider, deliver } = setup();
    const messages = [await deliver("Read", { age: 3 * HOUR }), await deliver("Filed", { age: 2 * DAY }), await deliver("Deleted", { age: HOUR })];
    const [read, filed, deleted] = messages as [FakeMessage, FakeMessage, FakeMessage];
    let state = await syncAll(provider, null);
    await provider.apply([{ op: "seen", ref: read.id, seen: true }, place(filed, false, { category: "receipt", task: true }), { op: "trash", ref: deleted.id }]);
    clock.pass(HOUR);
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, [...state.changed].sort(), state.removed], [[], messages.map(({ id }) => id).sort(), []]);
    assert.equal(state.view.get(read.id)!.seen, true);
    assert.deepEqual(state.view.get(filed.id)!.placement, { inInbox: false, category: "receipt", screened: false, stack: null, trashed: false, spam: false, task: true });
    assert.equal(state.view.get(deleted.id)!.placement.trashed, true);
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.changed, state.removed], [[], [], []]);
  });
});
