/** After Outlook's first sync: what other apps, rules and the person do in the mailbox, folder by folder. */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { syncAll, type FakeMessage } from "../../src/testing/index.ts";
import { DAY, held, HOUR, MINUTE, sentWhole, setup, subjects } from "./setup.ts";

describe("Outlook: changes made elsewhere", () => {
  it("a move in another app keeps the message and its ref: it is changed, not sent again", async () => {
    const { fake, provider, deliver } = setup();
    const folder = fake.mailbox.addFolder("Clients");
    const mail = await deliver("Moved", { age: DAY });
    let state = await syncAll(provider, null);
    for (const [to, inInbox] of [[folder.id, false], [fake.mailbox.known("archive").id, false], [fake.mailbox.known("inbox").id, true]] as const) {
      fake.mailbox.move(mail, to);
      state = await syncAll(provider, state);
      assert.deepEqual([state.upserted, state.changed, state.removed], [[], [mail.id], []]);
      assert.equal(held(state, "Moved").placement.inInbox, inInbox);
    }
    assert.deepEqual([...state.view.keys()], [mail.id]);
  });

  it("mail a rule files into the person's folder is sent whole, outside the inbox", async () => {
    const { fake, provider, deliver } = setup();
    const folder = fake.mailbox.addFolder("Newsletters");
    let state = await syncAll(provider, null);
    const mail = await deliver("Filed by a rule", { folder: folder.id });
    state = await syncAll(provider, state);
    assert.deepEqual(state.upserted, [mail.id]);
    assert.deepEqual(held(state, "Filed by a rule").placement, { inInbox: false, category: null, screened: false, stack: null, trashed: false, spam: false });
    // One a rule moved after it was sent whole from the Inbox.
    const other = await deliver("Moved by a rule");
    state = await syncAll(provider, state);
    fake.mailbox.move(other, folder.id);
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.changed], [[], [other.id]]);
  });

  it("reading, and categories: ours are read by name whatever their case, the person's say nothing", async () => {
    const { fake, provider, deliver } = setup();
    const mail = await deliver("Mail", { categories: ["Red category", "Family"] });
    let state = await syncAll(provider, null);
    assert.deepEqual([held(state, "Mail").seen, held(state, "Mail").placement.category], [false, null]);
    fake.mailbox.setRead(mail, true);
    fake.mailbox.setCategories(mail, ["Red category", "usual mail/RECEIPTS", "Usual Mail/Screening", "Usual Mail/Tasks"]);
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.changed], [[], [mail.id]]);
    assert.equal(held(state, "Mail").seen, true);
    assert.deepEqual(held(state, "Mail").placement, { inInbox: true, category: "receipt", screened: true, stack: null, trashed: false, spam: false, task: true });
    fake.mailbox.setCategories(mail, ["Usual Mail/Newsletters", "Usual Mail/Receipts"]);
    state = await syncAll(provider, state);
    assert.deepEqual(held(state, "Mail").placement.categories, ["newsletter", "receipt"]);
  });

  it("deleted, it is trashed; taken out again by the person it comes whole, as the server may never have kept it", async () => {
    const { fake, provider, deliver } = setup();
    const mail = await deliver("Mail", { age: 3 * DAY });
    let state = await syncAll(provider, null);
    fake.mailbox.move(mail, fake.mailbox.known("deleteditems").id);
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.changed, held(state, "Mail").placement.trashed], [[], [mail.id], true]);
    fake.mailbox.move(mail, fake.mailbox.known("inbox").id);
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.changed, held(state, "Mail").placement.trashed], [[mail.id], [], false]);
  });

  it("taken out of Deleted Items by us it is only changed", async () => {
    const { provider, deliver } = setup();
    const mail = await deliver("Mail", { age: 3 * DAY });
    let state = await syncAll(provider, null);
    assert.deepEqual(await provider.apply([{ op: "trash", ref: mail.id }]), [{ ok: true, ref: mail.id }]);
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.changed], [[], [mail.id]]);
    assert.deepEqual(await provider.apply([{ op: "untrash", ref: mail.id, inInbox: true, category: null, screened: false }]), [{ ok: true, ref: mail.id }]);
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.changed, held(state, "Mail").placement.inInbox], [[], [mail.id], true]);
    // The next time it may be the person.
    await provider.apply([{ op: "trash", ref: mail.id }]);
    state = await syncAll(provider, state);
    await provider.apply([{ op: "untrash", ref: mail.id, inInbox: true, category: null, screened: false }]);
    state = await syncAll(provider, state);
    assert.deepEqual(state.changed, [mail.id]);
  });

  it("mail that comes out of Junk Email is sent whole, mail put there is changed", async () => {
    const { fake, provider, deliver } = setup();
    const junk = await deliver("Junk", { folder: "junkemail", age: 3 * DAY });
    const mail = await deliver("Mail", { age: 3 * DAY });
    let state = await syncAll(provider, null);
    assert.equal(held(state, "Junk").placement.spam, true);
    fake.mailbox.move(junk, fake.mailbox.known("inbox").id);
    fake.mailbox.move(mail, fake.mailbox.known("junkemail").id);
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.changed], [[junk.id], [mail.id]]);
    assert.deepEqual([held(state, "Junk").placement.spam, held(state, "Mail").placement.spam], [false, true]);
  });

  it("deleted for good it is removed, and sent whole if it comes back", async () => {
    const { fake, provider, deliver } = setup();
    const mail = await deliver("Mail", { age: 3 * DAY });
    let state = await syncAll(provider, null);
    fake.mailbox.remove(mail);
    state = await syncAll(provider, state);
    assert.deepEqual([state.removed, state.view.size], [[mail.id], 0]);
    fake.mailbox.putBack(mail, fake.mailbox.known("inbox").id);
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.view.size], [[mail.id], 1]);
  });

  it("moved to where nothing is synced it is removed, and it comes back whole", async () => {
    const { fake, provider, deliver } = setup();
    const hidden = fake.mailbox.addFolder("Hidden", null, { hidden: true });
    const mail = await deliver("Mail", { age: 3 * DAY });
    let state = await syncAll(provider, null);
    fake.mailbox.move(mail, hidden.id);
    state = await syncAll(provider, state);
    assert.deepEqual(state.removed, [mail.id]);
    fake.mailbox.move(mail, fake.mailbox.known("archive").id);
    state = await syncAll(provider, state);
    assert.deepEqual(state.upserted, [mail.id]);
  });

  it("a message deleted between two requests is removed or left out, and the rest goes on", async () => {
    const { fake, provider, deliver } = setup();
    const known = await deliver("Known", { age: DAY });
    let state = await syncAll(provider, null);
    fake.mailbox.setRead(known, true);
    const fresh = await deliver("Fresh");
    await deliver("Stays");
    // After the folder's changes named it, before it is looked at; and before it is read.
    fake.before(/^GET \/me\/messages\/[^?]+\?\$select/, () => fake.mailbox.remove(known));
    fake.before(/\$value/, () => fake.mailbox.remove(fresh));
    state = await syncAll(provider, state);
    assert.deepEqual(subjects(state.view.values()), ["Stays"]);
    assert.ok(state.removed.includes(known.id));
  });

  it("mail brought into the mailbox later is sent whole, however long ago it was received", async () => {
    const { clock, provider, deliver } = setup();
    let state = await syncAll(provider, null);
    clock.pass(DAY);
    await deliver("From another mailbox", { age: 900 * DAY, created: clock.now(), folder: "archive" });
    state = await syncAll(provider, state);
    assert.deepEqual(sentWhole(state), ["From another mailbox"]);
  });

  it("a mail whose sender wrote a time still to come is sent once, and is changed after", async () => {
    const { clock, fake, provider, deliver } = setup();
    let state = await syncAll(provider, null);
    const mail = await deliver("From the future", { date: new Date(clock.now() + 400 * DAY) });
    state = await syncAll(provider, state);
    assert.deepEqual(state.upserted, [mail.id]);
    for (let day = 0; day < 4; day++) {
      clock.pass(DAY);
      fake.mailbox.setRead(mail, day % 2 === 0);
      state = await syncAll(provider, state);
      assert.deepEqual([state.upserted, state.changed], [[], [mail.id]]);
    }
    // Also once so much other mail came that the cursor no longer names it among what was sent lately.
    const cursor = state.cursor.replace(/,"k":"[^"]*"/, "");
    assert.notEqual(cursor, state.cursor);
    fake.mailbox.setRead(mail, true);
    state = await syncAll(provider, { ...state, cursor });
    assert.deepEqual([state.upserted, state.changed], [[], [mail.id]]);
  });

  it("drafts are never reported; the mail one becomes is, once it is sent", async () => {
    const { fake, provider, deliver } = setup();
    let state = await syncAll(provider, null);
    const folder = fake.mailbox.addFolder("Clients");
    const draft = await deliver("Written in Outlook", { folder: "drafts", isDraft: true, from: "me@mail.example", to: "ann@people.example" });
    state = await syncAll(provider, state);
    fake.mailbox.move(draft, folder.id);
    fake.mailbox.setCategories(draft, ["Usual Mail/Newsletters"]);
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, state.changed, state.removed], [[], [], []]);
    fake.drafts.send(draft);
    state = await syncAll(provider, state);
    assert.deepEqual([state.upserted, held(state, "Written in Outlook").outgoing], [[draft.id], true]);
  });

  it("a draft written long ago is new mail once it is sent, whatever its other dates say", async () => {
    const { clock, fake, provider, deliver } = setup();
    const draft = await deliver("Written long ago", { folder: "drafts", isDraft: true, age: 90 * DAY });
    let state = await syncAll(provider, null);
    clock.pass(HOUR);
    // As when Outlook keeps the time the draft was made as the one it was received at.
    fake.mailbox.takeOut(draft);
    Object.assign(draft, { isDraft: false, sent: clock.now() });
    fake.mailbox.putBack(draft, fake.mailbox.known("sentitems").id);
    state = await syncAll(provider, state);
    assert.deepEqual(state.upserted, [draft.id]);
  });

  it("changes of long ago's mail stay changes, whatever the cursor has forgotten", async () => {
    const { clock, fake, provider, deliver } = setup();
    const old = await deliver("Old", { age: DAY });
    let state = await syncAll(provider, null);
    for (let i = 0; i < 6; i++) {
      clock.pass(9 * HOUR);
      const mail = await deliver(`Later ${i}`);
      state = await syncAll(provider, state);
      assert.deepEqual(state.upserted, [mail.id]);
      fake.mailbox.setRead(old, i % 2 === 0);
      fake.mailbox.setRead(mail, true);
      state = await syncAll(provider, state);
      assert.deepEqual([state.upserted, state.changed.sort()], [[], [old.id, mail.id].sort()]);
    }
  });

  it("the same cursor again gives the same again, as when the server stopped before storing a batch", async () => {
    const { fake, open, deliver } = setup();
    const mail = await deliver("Mail", { age: DAY });
    const state = await syncAll(open(), null);
    fake.mailbox.setRead(mail, true);
    const fresh = await deliver("Fresh");
    for (let i = 0; i < 2; i++) {
      const batch = await open().sync(state.cursor);
      assert.deepEqual([batch.upserted.map(({ ref }) => ref), batch.changed?.map(({ ref }) => ref)], [[fresh.id], [mail.id]]);
    }
  });

  it("asks for nothing beside the folders' changes when these say everything", async () => {
    const { fake, provider, deliver } = setup({ wholeEntries: true });
    const mail = await deliver("Mail", { age: DAY });
    let state = await syncAll(provider, null);
    fake.mailbox.setRead(mail, true);
    fake.taken();
    state = await syncAll(provider, state);
    assert.deepEqual(state.changed, [mail.id]);
    assert.deepEqual(fake.taken().filter(({ url }) => /^\/me\/messages/.test(url)), []);
  });

  it("a quiet mailbox costs one batch a visit", async () => {
    const { clock, fake, provider, deliver } = setup({}, { folderRefreshMs: 5 * MINUTE });
    await deliver("Mail", { age: DAY });
    let state = await syncAll(provider, null);
    fake.taken();
    for (let i = 0; i < 4; i++) {
      clock.pass(MINUTE);
      const before = state.cursor;
      state = await syncAll(provider, state);
      assert.deepEqual([state.upserted, state.changed, state.removed], [[], [], []]);
      assert.equal(fake.taken().filter(({ part }) => !part).length, 1);
      // The first visit after the first sync writes down when it was; from then on there is nothing to store.
      if (i > 0) assert.equal(state.cursor, before, "an unchanged cursor needn't be stored");
    }
    clock.pass(2 * MINUTE);
    await syncAll(provider, state);
    assert.ok(fake.taken().some(({ url }) => url.startsWith("/me/mailFolders?")), "the folders are read again after a while");
  });
});

describe("Outlook: what Graph leaves out or refuses", () => {
  it("a message it won't show is tried at one more visit, then left, and holds nothing up", async () => {
    const { fake, provider, deliver } = setup();
    const odd = await deliver("Odd", { age: DAY });
    const other = await deliver("Other", { age: DAY });
    let state = await syncAll(provider, null);
    fake.mailbox.setRead(odd, true);
    fake.mailbox.setRead(other, true);
    fake.failNext(100, { status: 400, code: "ErrorCorruptData", match: new RegExp(`^GET /me/messages/${odd.id.replace(/[/+]/g, "\\$&")}\\?`) });
    state = await syncAll(provider, state);
    assert.deepEqual(state.changed, [other.id]);
    fake.taken();
    state = await syncAll(provider, state);
    assert.equal(fake.taken().filter(({ url }) => url.includes(odd.id)).length, 1);
    state = await syncAll(provider, state);
    assert.equal(fake.taken().filter(({ url }) => url.includes(odd.id)).length, 0);
    // Whole again once it can be shown and changes.
    fake.clearFaults();
    fake.mailbox.setRead(odd, false);
    state = await syncAll(provider, state);
    assert.deepEqual(state.changed, [odd.id]);
  });

  it("a mailbox that is too busy fails the call, and the same cursor goes on later with nothing missed", async () => {
    const { fake, open, deliver } = setup({}, { maxRetries: 1 });
    const mail = await deliver("Mail", { age: DAY });
    let state = await syncAll(open(), null);
    fake.mailbox.setRead(mail, true);
    await deliver("Fresh");
    for (const match of [/messages\/delta/, /^GET \/me\/messages\/[^?]+\?\$select/, /\$value/]) {
      for (const fault of [{ status: 503 }, { status: 429 }]) {
        fake.failNext(100, { ...fault, match });
        await assert.rejects(open().sync(state.cursor), { name: "GraphError" });
        fake.clearFaults();
      }
    }
    state = await syncAll(open(), state);
    assert.deepEqual([sentWhole(state), state.changed], [["Fresh"], [mail.id]]);
  });

  it("goes on after a message left a folder and came back, which Outlook may say nothing of", async () => {
    const { fake, provider, deliver } = setup({ missesReturns: true });
    const mail = await deliver("Mail", { age: DAY });
    let state = await syncAll(provider, null);
    fake.mailbox.move(mail, fake.mailbox.known("archive").id);
    fake.mailbox.setRead(mail, true);
    fake.mailbox.move(mail, fake.mailbox.known("inbox").id);
    state = await syncAll(provider, state);
    // Microsoft's own known issue: the change isn't told, and nothing here can know.
    assert.deepEqual([state.changed, held(state, "Mail").seen], [[], false]);
    fake.mailbox.setCategories(mail, ["Usual Mail/Newsletters"]);
    state = await syncAll(provider, state);
    assert.deepEqual([state.changed, held(state, "Mail").seen], [[mail.id], true]);
  });
});

describe("Outlook: many changes at once", () => {
  it("no call gives more than was asked for, even when a page holds more, and every message comes once", async () => {
    for (const graph of [{}, { deltaPage: { always: 7 } }, { deltaPage: { most: 2 } }, { wholeEntries: true, deltaPage: { always: 50 } }]) {
      const { fake, open, deliver } = setup(graph);
      const folder = fake.mailbox.addFolder("Clients");
      const known = [];
      for (let i = 0; i < 9; i++) known.push(await deliver(`Known ${i}`, { age: DAY + i * HOUR }));
      let state = await syncAll(open(), null);
      for (let i = 0; i < 11; i++) await deliver(`Fresh ${i}`, i % 3 === 0 ? { folder: folder.id } : {});
      for (const mail of known.slice(0, 5)) fake.mailbox.move(mail, folder.id);
      for (const mail of known.slice(5)) fake.mailbox.setRead(mail, true);
      // A provider of its own for every call: all that is left over is in the cursor.
      const calls = [];
      for (let more = true, cursor = state.cursor; more;) {
        const batch = await open().sync(cursor, { limit: 3 });
        calls.push(batch);
        ({ cursor, more } = batch);
        assert.ok(batch.upserted.length + (batch.changed?.length ?? 0) <= 3, JSON.stringify(graph));
        assert.ok(calls.length < 40);
      }
      const whole = calls.flatMap(({ upserted }) => upserted.map(({ subject }) => subject));
      assert.deepEqual(whole.sort(), Array.from({ length: 11 }, (_, i) => `Fresh ${i}`).sort(), JSON.stringify(graph));
      assert.deepEqual([...new Set(calls.flatMap(({ changed }) => changed?.map(({ ref }) => ref) ?? []))].sort(), known.map(({ id }) => id).sort());
      state = await syncAll(open(), { ...state, cursor: calls.at(-1)!.cursor });
      assert.deepEqual([state.upserted, state.changed, state.removed], [[], [], []]);
    }
  });

  it("takes no more folders' changes than a call can tell of, so the cursor stays small", async () => {
    const { fake, open, deliver } = setup();
    const mail: FakeMessage[] = [];
    for (let i = 0; i < 15; i++) {
      const folder = fake.mailbox.addFolder(`Folder ${i}`);
      for (let n = 0; n < 30; n++) mail.push(await deliver(`Mail ${n}`, { folder: folder.id, age: 5 * DAY }));
    }
    let { cursor } = await syncAll(open(), null);
    for (const message of mail) fake.mailbox.setRead(message, true);
    const told = new Set<string>();
    for (let more = true; more;) {
      const batch = await open().sync(cursor, { limit: 50 });
      for (const { ref } of batch.changed ?? []) told.add(ref);
      ({ cursor, more } = batch);
      const { c = [] } = JSON.parse(cursor.slice("outlook1.".length)) as { c?: string[] };
      assert.ok(c.length <= 50, `${c.length} messages wait in the cursor`);
    }
    assert.equal(told.size, mail.length);
  });

  it("mail that comes out of Junk Email stays whole when it has to wait for a later call", async () => {
    const { fake, open, deliver } = setup({ deltaPage: { always: 50 } });
    const junk = [];
    for (let i = 0; i < 6; i++) junk.push(await deliver(`Junk ${i}`, { folder: "junkemail", age: 5 * DAY + i }));
    let state = await syncAll(open(), null);
    for (const mail of junk) fake.mailbox.move(mail, fake.mailbox.known("inbox").id);
    const seen = [];
    for (let more = true, cursor = state.cursor; more;) {
      const batch = await open().sync(cursor, { limit: 2 });
      seen.push(...batch.upserted.map(({ ref }) => ref));
      ({ cursor, more } = batch);
      state = { ...state, cursor };
    }
    assert.deepEqual(seen.sort(), junk.map(({ id }) => id).sort());
  });
});

describe("Outlook: very many folders", () => {
  it("looks at Outlook's own on every visit and at the others in turn, and calls nothing old before it looked", async () => {
    const { clock, fake, open, deliver } = setup({}, { foldersPerVisit: 9 });
    const folders = Array.from({ length: 13 }, (_, i) => fake.mailbox.addFolder(`Folder ${i}`));
    let state = await syncAll(open(), null);
    // Ten hours between visits: a tour of all folders takes days, longer than mail counts as new.
    for (let round = 0; round < 3; round++) {
      await deliver(`Inbox ${round}`);
      for (const [i, folder] of folders.entries()) await deliver(`${round} in folder ${i}`, { folder: folder.id });
      state = await syncAll(open(), state);
      assert.ok(sentWhole(state).includes(`Inbox ${round}`), "the Inbox is looked at first");
      for (let visits = 0; visits < 5; visits++) {
        clock.pass(10 * HOUR);
        state = await syncAll(open(), state);
        assert.deepEqual(state.unknownChanged, []);
      }
      assert.equal(state.view.size, (round + 1) * 14);
    }
    fake.taken();
    await syncAll(open(), state);
    assert.ok(fake.taken().filter(({ url }) => url.includes("/messages/delta")).length <= 9);
  });
});

describe("Outlook: a folder's place Outlook no longer knows", () => {
  it("lists the window again with reset: what is gone is dropped, what is new or changed since comes whole, the rest is changed", async () => {
    const { clock, fake, open, deliver } = setup();
    const old = [];
    for (let i = 0; i < 6; i++) old.push(await deliver(`Old ${i}`, { age: (i + 5) * DAY }));
    let state = await syncAll(open(), null);
    clock.pass(DAY);
    fake.mailbox.remove(old[0]!);
    fake.mailbox.setRead(old[1]!, true);
    fake.mailbox.move(old[2]!, fake.mailbox.known("archive").id);
    await deliver("New");
    fake.delta.expire();
    fake.taken();
    state = await syncAll(open(), state, 2);
    assert.equal(state.resets, 1);
    assert.equal(state.log[0]!.reset, true);
    assert.ok(state.log.every((batch) => batch.progress === undefined));
    // What changed since the last good look goes whole too: it may have been in a bin, where the server didn't take it.
    assert.deepEqual([sentWhole(state), state.dropped], [["New", "Old 1", "Old 2"], [old[0]!.id]]);
    assert.deepEqual(state.changed.sort(), old.slice(3).map(({ id }) => id).sort());
    assert.deepEqual([held(state, "Old 1").seen, held(state, "Old 2").placement.inInbox], [true, false]);
    // And it follows changes from there.
    fake.mailbox.setRead(old[3]!, true);
    state = await syncAll(open(), state);
    assert.deepEqual([state.resets, state.changed], [0, [old[3]!.id]]);
  });

  it("takes every code Microsoft uses for it", async () => {
    const faults = [
      { status: 410, code: "SyncStateNotFound" },
      { status: 410, code: "Gone" },
      { status: 400, code: "syncStateNotFound" },
      { status: 400, code: "SyncStateInvalid" },
      { status: 409, code: "resyncRequired" },
    ];
    for (const fault of faults) {
      const { fake, open, deliver } = setup();
      await deliver("Mail");
      let state = await syncAll(open(), null);
      // Once when it is met, and once when it is looked for.
      fake.failNext(2, { ...fault, match: new RegExp(`${fake.mailbox.known("inbox").id.replace(/[/+]/g, "\\$&")}.*deltatoken`) });
      state = await syncAll(open(), state);
      assert.deepEqual([state.resets, state.view.size], [1, 1], fault.code);
    }
  });

  it("begins again only for the folder that lost its place, and loses nothing the call had from the others", async () => {
    const { fake, open, deliver } = setup();
    const folder = fake.mailbox.addFolder("Clients");
    const mail = await deliver("Mail", { age: 5 * DAY });
    const filed = await deliver("Filed", { age: 5 * DAY, folder: folder.id });
    let state = await syncAll(open(), null);
    fake.mailbox.setRead(mail, true);
    fake.mailbox.setRead(filed, true);
    fake.delta.expire(folder.id);
    fake.taken();
    state = await syncAll(open(), state);
    assert.deepEqual([held(state, "Mail").seen, held(state, "Filed").seen, state.dropped], [true, true, []]);
    const first = fake.taken().filter(({ url }) => /messages\/delta\?\$select/.test(url));
    assert.equal(first.length, 1);
    assert.ok(first[0]!.url.includes(folder.id));
  });

  it("mail from before the window, which the new listing doesn't cover, isn't lost with the call that found out", async () => {
    const { clock, fake, open, deliver } = setup();
    const provider = open({ since: new Date(clock.now() - 30 * DAY).toISOString() });
    let state = await syncAll(provider, null);
    clock.pass(HOUR);
    // The Inbox tells of it in the same answer in which the Archive's place turns out to be lost.
    await deliver("Brought in, received long ago", { age: 900 * DAY, created: clock.now() });
    fake.delta.expire(fake.mailbox.known("archive").id);
    state = await syncAll(provider, state);
    assert.deepEqual([state.resets, sentWhole(state)], [1, []]);
    state = await syncAll(provider, state);
    assert.deepEqual([state.resets, sentWhole(state)], [0, ["Brought in, received long ago"]]);
  });

  it("holds the first window, survives a restart in the middle, and takes what changes meanwhile", async () => {
    const { clock, fake, open, deliver } = setup();
    for (let day = 1; day <= 8; day++) await deliver(`Day ${day}`, { age: day * DAY });
    const since = new Date(clock.now() - 6 * DAY - HOUR).toISOString();
    let state = await syncAll(open({ since }), null);
    assert.equal(state.view.size, 6);
    fake.delta.expire();
    // The window the settings have now is smaller; what was taken stays.
    const smaller = { since: new Date(clock.now() - 2 * DAY).toISOString() };
    const calls = [];
    let cursor = state.cursor;
    for (let more = true; more;) {
      const batch = await open(smaller).sync(cursor, { limit: 2 });
      calls.push(batch);
      ({ cursor, more } = batch);
      if (calls.length === 1) await deliver("Meanwhile");
    }
    assert.deepEqual(calls.map(({ reset }) => reset ?? false), [true, ...calls.slice(1).map(() => false)]);
    const named = new Set(calls.flatMap((batch) => [...batch.upserted.map(({ ref }) => ref), ...(batch.changed ?? []).map(({ ref }) => ref)]));
    assert.deepEqual([...state.view.keys()].filter((ref) => !named.has(ref)), []);
    state = await syncAll(open(smaller), { ...state, cursor });
    assert.deepEqual([sentWhole(state), state.resets], [["Meanwhile"], 0]);
  });
});
