/** Outlook's first sync: the window newest first, how far it has got, a restart or a smaller window in the middle. */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import type { SyncBatch, SyncProgress } from "@usualmail/core";
import { syncAll } from "../../src/testing/index.ts";
import { DAY, failure, held, HOUR, MINUTE, sentWhole, setup, subjects } from "./setup.ts";

/** Calls `sync` until the first sync is over, each time on a provider of its own: a restart after every batch. */
async function batches(open: () => { sync(cursor: string | null, options: { limit: number }): Promise<SyncBatch> }, limit: number, most = 200): Promise<SyncBatch[]> {
  const out: SyncBatch[] = [];
  let cursor: string | null = null;
  for (let i = 0; i < most; i++) {
    const batch: SyncBatch = await open().sync(cursor, { limit });
    out.push(batch);
    cursor = batch.cursor;
    if (!batch.more) return out;
  }
  throw new Error("The first sync didn't end");
}

describe("Outlook: the first sync", () => {
  it("takes only the window, newest first, from every folder that holds mail, and counts as it goes", async () => {
    const { fake, open, deliver, clock } = setup();
    const own = fake.mailbox.addFolder("Projects");
    const nested = fake.mailbox.addFolder("Boats", own.id);
    await deliver("Too old", { age: 40 * DAY });
    await deliver("In a folder inside another", { age: 5 * DAY, folder: nested.id });
    await deliver("Sent", { age: 4 * DAY, folder: "sentitems", isRead: true });
    await deliver("Archived", { age: 3 * DAY, folder: "archive" });
    await deliver("Deleted", { age: 2 * DAY, folder: "deleteditems" });
    await deliver("Newest", { age: 1 * DAY });
    const since = new Date(clock.now() - 30 * DAY).toISOString();
    const all = await batches(() => open({ since }), 2);
    assert.deepEqual(subjects(all.flatMap((batch) => batch.upserted)), ["Newest", "Deleted", "Archived", "Sent", "In a folder inside another"]);
    assert.deepEqual(all.map((batch) => batch.progress), [{ sent: 2, total: 5 }, { sent: 4, total: 5 }, { sent: 5, total: 5 }]);
    assert.ok(all.every((batch) => batch.reset === undefined && batch.changed === undefined && batch.removed.length === 0));
    const [newest, deleted, archived, sent, inFolder] = all.flatMap((batch) => batch.upserted);
    assert.equal(newest!.placement.inInbox, true);
    assert.equal(deleted!.placement.trashed, true);
    assert.equal(archived!.placement.inInbox, false);
    assert.equal(sent!.outgoing, true);
    assert.equal(sent!.seen, true);
    assert.equal(inFolder!.placement.inInbox, false);
    assert.equal(inFolder!.outgoing, false);
  });

  it("leaves out drafts and the folders that aren't the person's mail, and doesn't count them in the end", async () => {
    const { fake, provider, deliver } = setup();
    const hidden = fake.mailbox.addFolder("Hidden", null, { hidden: true });
    await deliver("Mail");
    await deliver("A draft", { folder: "drafts", isDraft: true });
    await deliver("On its way", { folder: "outbox" });
    await deliver("A chat", { folder: "conversationhistory" });
    await deliver("A conflict", { folder: "conflicts" });
    for (let i = 0; i < 5; i++) await deliver(`In a hidden folder ${i}`, { folder: hidden.id });
    const state = await syncAll(provider, null);
    assert.deepEqual(subjects(state.view.values()), ["Mail"]);
    assert.deepEqual(state.log.at(-1)!.progress, { sent: 1, total: 1 });
    // One look at a folder Outlook doesn't list is enough.
    assert.ok(fake.requests.filter(({ url }) => url.startsWith("/me/mailFolders?")).length <= 3);
  });

  it("an empty window is over at once: nothing of nothing", async () => {
    const { provider } = setup();
    const batch = await provider.sync(null);
    assert.deepEqual([batch.upserted, batch.more, batch.progress], [[], false, { sent: 0, total: 0 }]);
    const next = await provider.sync(batch.cursor);
    assert.deepEqual([next.upserted, next.removed, next.changed, next.more, next.progress], [[], [], undefined, false, undefined]);
  });

  it("says how far it is while a batch is under way", async () => {
    const { provider, deliver } = setup();
    for (let i = 0; i < 3; i++) await deliver(`Mail ${i}`);
    const said: SyncProgress[] = [];
    await provider.sync(null, { onProgress: (progress) => said.push(progress) });
    assert.deepEqual(said, [{ sent: 1, total: 3 }, { sent: 2, total: 3 }, { sent: 3, total: 3 }]);
  });

  it("shows no count when Graph gives none", async () => {
    const { fake, open, deliver } = setup();
    await deliver("Mail");
    fake.failNext(1, { status: 400, code: "BadRequest", match: /\$count=true/ });
    const [batch] = await batches(open, 5);
    assert.deepEqual([subjects(batch!.upserted), batch!.progress], [["Mail"], undefined]);
  });

  it("lists mail received in the same second once each, however small the batches", async () => {
    const { open, deliver, clock } = setup();
    const at = clock.now() - HOUR;
    for (let i = 0; i < 7; i++) await deliver(`Same second ${i}`, { received: at + i * 10 });
    const all = await batches(open, 2);
    assert.deepEqual(subjects(all.flatMap((batch) => batch.upserted)), [6, 5, 4, 3, 2, 1, 0].map((i) => `Same second ${i}`));
  });

  it("goes on after a restart from where the last stored batch ended, with mail arriving, moving and going meanwhile", async () => {
    const { fake, open, deliver } = setup();
    const messages = [];
    for (let i = 0; i < 6; i++) messages.push(await deliver(`Mail ${i}`, { age: (10 - i) * HOUR }));
    const first = await open().sync(null, { limit: 2 });
    assert.deepEqual(subjects(first.upserted), ["Mail 5", "Mail 4"]);
    await deliver("Arrived meanwhile");
    fake.mailbox.move(messages[3]!, fake.mailbox.known("archive").id);
    fake.mailbox.remove(messages[2]!);
    fake.mailbox.setRead(messages[5]!, true);
    const second = await open().sync(first.cursor, { limit: 2 });
    assert.deepEqual(subjects(second.upserted), ["Mail 3", "Mail 1"]);
    assert.equal(second.upserted[0]!.placement.inInbox, false);
    // The same batch again, as when the server stopped before it stored this one.
    assert.deepEqual((await open().sync(first.cursor, { limit: 2 })).upserted.map(({ ref }) => ref), second.upserted.map(({ ref }) => ref));
    const third = await open().sync(second.cursor, { limit: 2 });
    assert.deepEqual(subjects(third.upserted), ["Mail 0"]);
    assert.deepEqual([third.more, third.progress], [false, { sent: 5, total: 5 }]);
    // What happened to mail already sent, and what arrived, comes right after.
    const after = await syncAll(open(), third.cursor);
    assert.deepEqual(sentWhole(after), ["Arrived meanwhile"]);
    assert.ok(after.changed.includes(messages[5]!.id), "read while the first sync ran");
    assert.ok(after.removed.includes(messages[2]!.id));
  });

  it("a window made smaller in the middle takes nothing older from then on; one made larger changes nothing", async () => {
    const { fake, open, deliver, clock } = setup();
    for (let day = 1; day <= 8; day++) await deliver(`Day ${day}`, { age: day * DAY });
    const since = (days: number) => ({ since: new Date(clock.now() - days * DAY - HOUR).toISOString() });
    const first = await open(since(7)).sync(null, { limit: 2 });
    assert.deepEqual([subjects(first.upserted), first.progress], [["Day 1", "Day 2"], { sent: 2, total: 7 }]);
    const wider = await open(since(30)).sync(first.cursor, { limit: 2 });
    assert.deepEqual([subjects(wider.upserted), wider.progress], [["Day 3", "Day 4"], { sent: 4, total: 7 }]);
    const smaller = await open(since(5)).sync(wider.cursor, { limit: 2 });
    assert.deepEqual([subjects(smaller.upserted), smaller.progress, smaller.more], [["Day 5"], { sent: 5, total: 5 }, false]);
    assert.deepEqual(smaller.removed, []);
    // Smaller than what was sent already: nothing is left.
    const over = await open(since(2)).sync(wider.cursor, { limit: 2 });
    assert.deepEqual([over.upserted, over.progress, over.more, over.removed], [[], { sent: 4, total: 4 }, false, []]);
    // Losing its place later, it still covers the window it began with: nothing sent before is dropped.
    const before = await syncAll(open(since(7)), null);
    fake.delta.expire();
    const again = await syncAll(open(since(2)), before);
    assert.equal(again.resets, 1);
    assert.deepEqual(again.dropped, []);
    assert.equal(again.view.size, 7);
  });

  it("goes on past drafts and mail that isn't synced, however many there are in a row, and counts them out", async () => {
    const { fake, open, deliver } = setup();
    const history = fake.mailbox.known("conversationhistory").id;
    for (let i = 0; i < 6; i++) await deliver(`Draft ${i}`, { folder: "drafts", isDraft: true, age: i * MINUTE });
    for (let i = 0; i < 6; i++) await deliver(`Chat ${i}`, { folder: history, age: HOUR + i * MINUTE });
    for (let day = 1; day <= 3; day++) await deliver(`Day ${day}`, { age: day * DAY });
    const all = await batches(open, 1);
    assert.deepEqual(subjects(all.flatMap((batch) => batch.upserted)), ["Day 1", "Day 2", "Day 3"]);
    assert.deepEqual(all.map(({ progress }) => progress), [{ sent: 1, total: 3 }, { sent: 2, total: 3 }, { sent: 3, total: 3 }]);
  });

  it("a message deleted between the listing and reading it is left out and counted out", async () => {
    const { fake, provider, deliver } = setup();
    const gone = await deliver("Gone", { age: HOUR });
    await deliver("There");
    fake.before(/\$value/, () => fake.mailbox.remove(gone));
    const batch = await provider.sync(null);
    assert.deepEqual([subjects(batch.upserted), batch.progress], [["There"], { sent: 1, total: 1 }]);
  });

  it("begins with nothing but the folders' places when there is much to go through, and says so", async () => {
    const { open, deliver, fake } = setup({ deltaPage: { always: 1 } });
    for (let i = 0; i < 25; i++) await deliver(`Mail ${i}`, { age: i * HOUR });
    const all = await batches(open, 50);
    assert.ok(all.length > 1);
    for (const batch of all.slice(0, -1)) assert.deepEqual([batch.upserted, batch.more, batch.progress], [[], true, { sent: 0, total: 25 }]);
    assert.equal(all.at(-1)!.upserted.length, 25);
    assert.ok(fake.peakInFlight <= 4);
  });

  it("doesn't take a cursor of another provider, or a damaged one", async () => {
    const { provider } = setup();
    assert.match((await failure(provider.sync("gmail1.abc"))).message, /doesn't belong to an Outlook inbox/);
    assert.match((await failure(provider.sync("outlook1.{\"v\":1}"))).message, /cursor is damaged/);
  });
});

describe("Outlook: a folder with more mail than a filtered delta query says", () => {
  it("is first read from the window's start only, then without a filter in the background, and nothing is missed", async () => {
    const graph = { filterCap: 6, wholeEntries: true };
    const { fake, open, deliver, clock } = setup(graph, { filterCap: 6 });
    for (let day = 1; day <= 12; day++) await deliver(`Day ${day}`, { age: day * DAY });
    const since = new Date(clock.now() - 3 * DAY - HOUR).toISOString();
    const provider = open({ since });
    let state = await syncAll(provider, null);
    assert.deepEqual(subjects(state.view.values()), ["Day 1", "Day 2", "Day 3"]);
    const inbox = () => fake.taken().filter(({ url }) => url.includes("/messages/delta") && url.includes(fake.mailbox.known("inbox").id));
    assert.ok(inbox().some(({ url }) => url.includes("$filter=receivedDateTime ge")), "the first round has a filter");
    // More new mail than a filter ever says in all: every one of it comes.
    for (let i = 0; i < 20; i++) {
      clock.pass(HOUR);
      await deliver(`New ${i}`);
      state = await syncAll(provider, state);
      assert.deepEqual(sentWhole(state), [`New ${i}`]);
    }
    assert.ok(!inbox().slice(-3).some(({ url }) => url.includes("$filter")));
  });

  it("is listed again, and read without a filter, when that query has said as much as one ever does", async () => {
    const { fake, open, deliver, clock } = setup({ filterCap: 6 }, { filterCap: 6 });
    for (let day = 1; day <= 9; day++) await deliver(`Day ${day}`, { age: day * DAY });
    const provider = open({ since: new Date(clock.now() - 4 * DAY - HOUR).toISOString() });
    const first = await syncAll(provider, null);
    // At once, before the folder is read in the background: the query says two of them, and nothing of the others.
    const names = Array.from({ length: 12 }, (_, i) => `New ${i}`);
    for (const name of names) {
      clock.pass(MINUTE);
      await deliver(name);
    }
    const state = await syncAll(provider, first);
    assert.deepEqual(sentWhole(state), [...names].reverse().concat("Day 1", "Day 2"), "all of them, and what may have been missed before");
    assert.deepEqual([state.resets, state.dropped, state.changed.length], [1, [], 2]);
    fake.taken();
    clock.pass(HOUR);
    await deliver("Later");
    const after = await syncAll(provider, state);
    assert.deepEqual([sentWhole(after), after.resets], [["Later"], 0]);
    assert.ok(!fake.taken().some(({ url }) => url.includes("/messages/delta") && url.includes("$filter")));
  });

  it("finds old mail brought into it meanwhile, which the filter hides", async () => {
    const { open, deliver, clock } = setup({ filterCap: 3 }, { filterCap: 3 });
    for (let day = 1; day <= 5; day++) await deliver(`Day ${day}`, { age: day * DAY });
    const provider = open({ since: new Date(clock.now() - DAY - HOUR).toISOString() });
    let state = await syncAll(provider, null);
    assert.deepEqual(subjects(state.view.values()), ["Day 1"]);
    clock.pass(HOUR);
    await deliver("Brought in, received long ago", { age: 900 * DAY, created: clock.now() });
    for (let i = 0; i < 3; i++) state = await syncAll(provider, state);
    assert.deepEqual(subjects(state.view.values()), ["Day 1", "Brought in, received long ago"]);
  });

  it("is read without a filter at once when the window alone holds as much as one says", async () => {
    const { fake, open, deliver, clock } = setup({ filterCap: 3 }, { filterCap: 3 });
    for (let hour = 1; hour <= 5; hour++) await deliver(`Hour ${hour}`, { age: hour * HOUR });
    const oldest = await deliver("Oldest of the window", { age: 6 * HOUR });
    const provider = open({ since: new Date(clock.now() - DAY).toISOString() });
    const state = await syncAll(provider, null);
    assert.equal(state.view.size, 6);
    fake.mailbox.remove(oldest);
    fake.taken();
    const after = await syncAll(provider, state);
    assert.deepEqual(after.removed, [oldest.id]);
    assert.ok(!fake.taken().some(({ url }) => url.includes("$filter=receivedDateTime ge") && url.includes("delta")));
    assert.equal(held(after, "Hour 1").subject, "Hour 1");
  });
});
