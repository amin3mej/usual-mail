/**
 * What no folder's list of changes says: mail that came to a folder and left it again between two readings, or moved
 * from a folder still to be read to one read before. Each of these was found by the random runs (random.test.ts).
 */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { syncAll, type FakeGraph, type FakeMessage } from "../../src/testing/index.ts";
import { DAY, held, HOUR, sentWhole, setup } from "./setup.ts";

/** The listing's own requests, not the count before it. */
const LISTING = /^GET \/me\/messages\?.*\$orderby/;

/** The requests for one folder's changes. Outlook's own folders are read in the order they were made: the Inbox first. */
function changesOf(fake: FakeGraph, folder: string): RegExp {
  return new RegExp(`${fake.mailbox.folder(folder).id.replace(/[/+]/g, "\\$&")}.*/messages/delta`);
}

describe("Outlook: mail that came and went between two readings", () => {
  it("listed by the first sync after its folder's place was taken, and deleted before the folder is read again, it is removed", async () => {
    const { clock, fake, open, deliver } = setup();
    await deliver("Mail", { age: DAY });
    let quick: FakeMessage | undefined;
    fake.before(LISTING, async () => void (quick = await deliver("Quick")));
    let state = await syncAll(open(), null);
    assert.deepEqual(sentWhole(state), ["Quick", "Mail"]);
    fake.mailbox.remove(quick!);
    clock.pass(HOUR);
    state = await syncAll(open(), state);
    assert.deepEqual([state.removed, state.view.size], [[quick!.id], 1]);
  });

  it("listed in Junk Email or Deleted Items, where the server doesn't take it, and brought out before the next reading, it comes whole", async () => {
    for (const bin of ["junkemail", "deleteditems"]) {
      const { clock, fake, open, deliver } = setup();
      let mail: FakeMessage | undefined;
      fake.before(LISTING, async () => void (mail = await deliver("Wanted", { folder: bin })));
      let state = await syncAll(open(), null);
      assert.deepEqual(sentWhole(state), ["Wanted"]);
      fake.mailbox.move(mail!, fake.mailbox.known("inbox").id);
      clock.pass(HOUR);
      state = await syncAll(open(), state);
      assert.deepEqual([sentWhole(state), held(state, "Wanted").placement.inInbox], [["Wanted"], true], bin);
    }
  });

  it("put from one bin into the other while they are read, and then brought out, it comes whole at once", async () => {
    const { clock, fake, open, deliver } = setup();
    const mail = await deliver("Wanted", { age: 5 * DAY, folder: "junkemail" });
    let state = await syncAll(open(), null);
    // Deleted Items has just been read, Junk Email not yet: only that one tells.
    fake.before(changesOf(fake, "junkemail"), () => fake.mailbox.move(mail, fake.mailbox.known("deleteditems").id));
    clock.pass(HOUR);
    state = await syncAll(open(), state);
    assert.equal(held(state, "Wanted").placement.trashed, true);
    fake.mailbox.move(mail, fake.mailbox.known("inbox").id);
    clock.pass(HOUR);
    state = await syncAll(open(), state);
    assert.deepEqual([sentWhole(state), state.changed, held(state, "Wanted").placement.inInbox], [["Wanted"], [], true]);
  });

  it("known only from the folder it left, and deleted before the one it went to is read, it is removed", async () => {
    const { clock, fake, open, deliver } = setup();
    const mail = await deliver("Mail", { age: 5 * DAY, folder: "archive" });
    let state = await syncAll(open(), null);
    // The Inbox has just been read, the Archive not yet.
    fake.before(changesOf(fake, "archive"), () => fake.mailbox.move(mail, fake.mailbox.known("inbox").id));
    clock.pass(HOUR);
    state = await syncAll(open(), state);
    assert.deepEqual([state.changed, held(state, "Mail").placement.inInbox], [[mail.id], true]);
    fake.mailbox.remove(mail);
    // A tour that began before it was reported can't tell; the one after it does.
    for (let visits = 0; visits < 2; visits++) {
      clock.pass(HOUR);
      state = await syncAll(open(), state);
    }
    assert.equal(state.view.size, 0);
  });

  it("moved on while the folders are read, it is told where it is", async () => {
    const { clock, fake, open, deliver } = setup();
    let quick: FakeMessage | undefined;
    fake.before(LISTING, async () => void (quick = await deliver("Quick", { folder: "archive" })));
    let state = await syncAll(open(), null);
    // The Inbox has just been read, the Archive not yet: neither tells of it.
    fake.before(changesOf(fake, "archive"), () => fake.mailbox.move(quick!, fake.mailbox.known("inbox").id));
    clock.pass(HOUR);
    state = await syncAll(open(), state);
    assert.deepEqual([state.view.size, held(state, "Quick").placement.inInbox], [1, true]);
  });

  it("moved on to where it looks the same, and deleted before the next reading, it is removed", async () => {
    const { clock, fake, open, deliver } = setup();
    fake.mailbox.addFolder("Clients");
    let quick: FakeMessage | undefined;
    fake.before(LISTING, async () => void (quick = await deliver("Quick", { folder: "Clients" })));
    let state = await syncAll(open(), null);
    // The Archive has just been read, the other folder not yet.
    fake.before(changesOf(fake, "Clients"), () => fake.mailbox.move(quick!, fake.mailbox.known("archive").id));
    clock.pass(HOUR);
    state = await syncAll(open(), state);
    fake.mailbox.remove(quick!);
    clock.pass(HOUR);
    state = await syncAll(open(), state);
    assert.deepEqual([state.removed, state.view.size], [[quick!.id], 0]);
  });

  it("moved while the folders are read and then back where it was, which Microsoft may not say, it is told where it is", async () => {
    for (const elsewhere of ["junkemail", "inbox"]) {
      const { clock, fake, open, deliver } = setup({ missesReturns: true });
      const mail = await deliver("Mail", { age: 5 * DAY, folder: "archive" });
      let state = await syncAll(open(), null);
      const { placement } = held(state, "Mail");
      // The folder it goes to has just been read, the Archive not yet: only that one tells.
      fake.before(changesOf(fake, "archive"), () => fake.mailbox.move(mail, fake.mailbox.known(elsewhere).id));
      clock.pass(HOUR);
      state = await syncAll(open(), state);
      assert.notDeepEqual(held(state, "Mail").placement, placement);
      fake.mailbox.move(mail, fake.mailbox.known("archive").id);
      clock.pass(HOUR);
      state = await syncAll(open(), state);
      assert.deepEqual([held(state, "Mail").placement, sentWhole(state)], [placement, elsewhere === "junkemail" ? ["Mail"] : []], elsewhere);
    }
  });

  it("Microsoft being too busy to say what became of it, or refusing to, only puts that off", async () => {
    for (const [status, subjects] of [[429, ["Quick"]], [429, ["Quick", "Quicker"]], [503, ["Quick"]], [500, ["Quick"]], [500, ["Quick", "Quicker"]]] as const) {
      const { clock, fake, open, deliver } = setup({}, { maxRetries: 1 });
      await deliver("Mail", { age: DAY });
      const quick: FakeMessage[] = [];
      fake.before(LISTING, async () => {
        for (const subject of subjects) quick.push(await deliver(subject));
      });
      let state = await syncAll(open(), null);
      for (const message of quick) fake.mailbox.remove(message);
      fake.failNext(2 * subjects.length, { status, match: /^GET \/me\/messages\/.*lastModifiedDateTime/ });
      clock.pass(HOUR);
      state = await syncAll(open(), state);
      assert.equal(state.view.size, 1 + subjects.length, "it can't be known yet");
      clock.pass(HOUR);
      state = await syncAll(open(), state);
      assert.deepEqual([state.removed.sort(), state.view.size], [quick.map(({ id }) => id).sort(), 1]);
    }
  });

  it("such mail is looked at once more only when its folder doesn't tell of it by itself, and then left alone", async () => {
    // Microsoft may not say that a message came back to a folder it left.
    for (const missesReturns of [false, true]) {
      const { clock, fake, open, deliver } = setup({ missesReturns }, { folderRefreshMs: DAY });
      const mail = await deliver("Mail", { age: 5 * DAY });
      fake.mailbox.move(mail, fake.mailbox.known("archive").id);
      const provider = open();
      let state = await syncAll(provider, null);
      fake.before(changesOf(fake, "archive"), () => fake.mailbox.move(mail, fake.mailbox.known("inbox").id));
      const looks = [];
      for (let visits = 0; visits < 4; visits++) {
        clock.pass(HOUR);
        fake.taken();
        state = await syncAll(provider, state);
        looks.push(fake.taken().filter(({ url }) => /^\/me\/messages\/.*lastModifiedDateTime/.test(url)).length);
      }
      assert.deepEqual(looks, [0, missesReturns ? 1 : 0, 0, 0]);
      assert.equal(held(state, "Mail").placement.inInbox, true);
    }
  });
});

describe("Outlook: mail that moves while the folders are read", () => {
  it("from one still to be read to one read before, it comes with the next reading, however old it is by then", async () => {
    const { clock, fake, open, deliver } = setup();
    let state = await syncAll(open(), null);
    // Nothing was read for three days; the mail came two days ago.
    clock.pass(3 * DAY);
    const mail = await deliver("Mail", { age: 2 * DAY, folder: "archive" });
    fake.before(changesOf(fake, "archive"), () => fake.mailbox.move(mail, fake.mailbox.known("inbox").id));
    state = await syncAll(open(), state);
    assert.equal(state.view.size, 0, "neither folder could tell of it");
    clock.pass(HOUR);
    state = await syncAll(open(), state);
    assert.deepEqual([sentWhole(state), state.unknownChanged], [["Mail"], []]);
  });
});

describe("Outlook: mail that leaves a folder just before the folder means something else", () => {
  it("deleted for good, or moved, it is still told once the folder is in Deleted Items, or out of it again", async () => {
    const { clock, fake, open, deliver } = setup();
    const folder = fake.mailbox.addFolder("Clients");
    const old = { age: 5 * DAY, folder: folder.id };
    const [gone, filed, stays] = [await deliver("Gone", old), await deliver("Filed", old), await deliver("Stays", old)];
    let state = await syncAll(open(), null);
    fake.mailbox.remove(gone);
    fake.mailbox.move(filed, fake.mailbox.known("inbox").id);
    folder.parent = fake.mailbox.known("deleteditems").id;
    clock.pass(HOUR);
    state = await syncAll(open(), state);
    assert.deepEqual([state.view.has(gone.id), held(state, "Filed").placement.inInbox, held(state, "Stays").placement.trashed], [false, true, true]);
    fake.mailbox.remove(stays);
    folder.parent = null;
    clock.pass(HOUR);
    state = await syncAll(open(), state);
    assert.deepEqual([state.view.has(stays.id), state.view.size], [false, 1]);
  });

  it("deleted for good after the folder's old place was read and before its new one is, it is told at the next reading", async () => {
    const { clock, fake, open, deliver } = setup();
    const folder = fake.mailbox.addFolder("Clients");
    const mail = await deliver("Mail", { age: 5 * DAY, folder: folder.id });
    let state = await syncAll(open(), null);
    folder.parent = fake.mailbox.known("deleteditems").id;
    // Only a first round names what it selects; every later one is a link.
    fake.before(new RegExp(`${folder.id.replace(/[/+]/g, "\\$&")}/messages/delta\\?\\$select`), () => fake.mailbox.remove(mail));
    clock.pass(HOUR);
    state = await syncAll(open(), state);
    assert.equal(state.view.size, 1, "neither place can tell of it");
    clock.pass(HOUR);
    state = await syncAll(open(), state);
    assert.deepEqual([state.removed, state.view.size], [[mail.id], 0]);
  });
});
