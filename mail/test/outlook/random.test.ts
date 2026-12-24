/**
 * A mailbox where anything happens in any order (mail arriving, read, filed, deleted, brought back, folders made, moved,
 * thrown away, places lost, answers that fail) between syncs that restart at any point: wherever it stops, once all of
 * it has been looked at, what a server would hold is what the mailbox has. The steps and their number are drawn from a
 * seed, so a failure can be run again, and more can be tried than a normal run does:
 * `USUAL_MAIL_SEEDS=1000-1400 node --test test/outlook/random.test.ts`.
 */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import type { ProviderMessage, SyncBatch } from "@usualmail/core";
import type { FakeGraph, FakeMessage } from "../../src/testing/index.ts";
import { DAY, HOUR, MINUTE, setup, type Setup } from "./setup.ts";

const [FIRST = 1, LAST = 24] = (process.env.USUAL_MAIL_SEEDS ?? "").split("-").filter(Boolean).map(Number);
const GROUPS = 4;
const MOST_STEPS = 45;

/** Numbers from 0 up to 1, always the same for one seed (mulberry32). */
function randomFrom(seed: number): () => number {
  let state = seed;
  return () => {
    state = (state + 0x6d2b79f5) | 0;
    let mixed = Math.imul(state ^ (state >>> 15), 1 | state);
    mixed = (mixed + Math.imul(mixed ^ (mixed >>> 7), 61 | mixed)) ^ mixed;
    return ((mixed ^ (mixed >>> 14)) >>> 0) / 4294967296;
  };
}

/** What the server keeps of the batches: mail it doesn't know that is junk or deleted isn't stored. */
class Held {
  readonly mail = new Map<string, ProviderMessage>();
  #listed: Set<string> | undefined;

  take(batch: SyncBatch): void {
    if (batch.reset) this.#listed = new Set();
    for (const message of batch.upserted) {
      this.#listed?.add(message.ref);
      if (this.mail.has(message.ref) || !(message.placement.spam || message.placement.trashed)) this.mail.set(message.ref, message);
    }
    for (const { ref, seen, placement } of batch.changed ?? []) {
      this.#listed?.add(ref);
      // The server ignores what it doesn't know. Mail that left a bin while its folders were being gone through may be told
      // this way at first: it is told whole once the bin has been read too.
      const known = this.mail.get(ref);
      if (known) this.mail.set(ref, { ...known, seen, placement });
    }
    for (const ref of batch.removed) this.mail.delete(ref);
    if (!batch.more && this.#listed) {
      for (const ref of this.mail.keys()) if (!this.#listed.has(ref)) this.mail.delete(ref);
      this.#listed = undefined;
    }
  }
}

type Place = "inbox" | "trash" | "spam" | "sent" | "other" | null;

/** What a folder means, worked out from the mailbox itself. */
function placeIn(fake: FakeGraph, id: string): Place {
  const folder = fake.mailbox.folders.get(id)!;
  const own: Record<string, Place> = { inbox: "inbox", deleteditems: "trash", junkemail: "spam", sentitems: "sent", archive: "other" };
  const above = folder.parent === null ? "other" : placeIn(fake, folder.parent);
  if (folder.hidden || above === null) return null;
  if (above === "trash" || above === "spam") return above;
  return folder.known === undefined ? "other" : own[folder.known] ?? null;
}

describe("Outlook: anything, in any order", () => {
  for (let group = 0; group < GROUPS; group++) {
    it(`what the server holds is what the mailbox has (runs of up to ${MOST_STEPS} steps, ${group + 1} of ${GROUPS})`, async () => {
      for (let seed = FIRST + group; seed <= LAST; seed += GROUPS) await run(seed);
    });
  }
});

async function run(seed: number): Promise<void> {
  const random = randomFrom(seed);
  const among = <T>(list: readonly T[]): T => list[Math.floor(random() * list.length)]!;
  const steps = 3 + Math.floor(random() * (MOST_STEPS - 2));
  const wholeEntries = random() < 0.3;
  const missesReturns = random() < 0.2;
  // Microsoft's 5,000: small, so some folders have more, and different, so that some filtered links reach it only later.
  const filterCap = 4 + (seed % 5) * 2;
  const at: Setup = setup(
    { wholeEntries, missesReturns, ...(random() < 0.4 && { deltaPage: { always: 1 + Math.floor(random() * 6) } }), filterCap },
    { filterCap, foldersPerVisit: random() < 0.4 ? 7 : 80, maxRetries: 1 },
  );
  const { clock, fake, deliver } = at;
  const own = Array.from({ length: 3 }, (_, i) => fake.mailbox.addFolder(`Folder ${i}`));
  const story: string[] = [];
  const since = clock.now() - 20 * DAY;
  const refresh = random() < 0.5 ? 0 : 3 * HOUR;
  const open = () => at.open({ since: new Date(since).toISOString(), folderRefreshMs: refresh });
  let provider = open();
  const server = new Held();
  let cursor: string | null = null;
  let count = 0;
  const synced = () => [...fake.mailbox.folders.values()].filter((folder) => !["drafts", "outbox", "conversationhistory", "syncissues", "conflicts"].includes(folder.known ?? ""));
  const name = (message: FakeMessage) => `${message.email.subject} (${fake.mailbox.folders.get(message.folder)!.name})`;

  const once = async (limit: number): Promise<boolean> => {
    if (random() < 0.3) provider = open();
    const batch: SyncBatch = await provider.sync(cursor, { limit });
    assert.ok(batch.upserted.length + (batch.changed?.length ?? 0) <= limit, `seed ${seed}: at most ${limit}`);
    server.take(batch);
    cursor = batch.cursor;
    return batch.more;
  };

  for (let i = 0; i < 8; i++) await deliver(`Before ${i}`, { age: Math.floor(random() * 30) * DAY + MINUTE, folder: among(synced()).id });
  for (let step = 0; step < steps; step++) {
    const all = fake.mailbox.all().filter((message) => !message.isDraft);
    const message = all.length ? among(all) : undefined;
    const dice = random();
    if (dice < 0.22 || !message) {
      const folder = among(random() < 0.6 ? [fake.mailbox.known("inbox")] : synced());
      const later = random() < 0.15;
      await deliver(`Mail ${++count}`, { folder: folder.id, ...(later && { age: Math.floor(random() * 15) * DAY, created: clock.now() }) });
      story.push(`${count} arrives in ${folder.name}${later ? ", dated back" : ""}`);
    } else if (dice < 0.34) {
      fake.mailbox.setRead(message, !message.isRead);
      story.push(`${name(message)} read ${message.isRead}`);
    } else if (dice < 0.42) {
      fake.mailbox.setCategories(message, random() < 0.5 ? ["Red", "Usual Mail/Receipts"] : ["Red"]);
      story.push(`${name(message)} gets categories`);
    } else if (dice < 0.6) {
      story.push(`${name(message)} moves`);
      fake.mailbox.move(message, among(synced()).id);
      story.push(`… to ${fake.mailbox.folders.get(message.folder)!.name}`);
    } else if (dice < 0.65) {
      story.push(`${name(message)} is gone for good`);
      fake.mailbox.remove(message);
    } else if (dice < 0.71) {
      const ref = message.id;
      const op = random() < 0.5 ? { op: "trash" as const, ref } : { op: "untrash" as const, ref, inInbox: random() < 0.5, category: null, screened: false };
      story.push(`we ${op.op} ${name(message)}`);
      // As the server does: only for what it holds.
      if (server.mail.has(ref)) await provider.apply([op]);
    } else if (dice < 0.75 && own.length < 9) {
      own.push(fake.mailbox.addFolder(`Folder ${own.length}`, random() < 0.5 ? null : among(own.filter(({ id }) => fake.mailbox.folders.has(id)))?.id ?? null));
      story.push(`${own.at(-1)!.name} is made`);
    } else if (dice < 0.8) {
      const folder = among(own);
      if (fake.mailbox.folders.has(folder.id)) {
        folder.parent = random() < 0.5 ? null : fake.mailbox.known(random() < 0.5 ? "deleteditems" : "archive").id;
        story.push(`${folder.name} moves into ${folder.parent === null ? "the top" : fake.mailbox.folders.get(folder.parent)!.name}`);
      }
    } else if (dice < 0.82 && fake.mailbox.folders.has(own[0]!.id) && own.length > 3) {
      const folder = own.shift()!;
      story.push(`${folder.name} is deleted for good`);
      fake.mailbox.deleteFolder(folder.id);
    } else if (dice < 0.86) {
      const lost = random() < 0.5 ? undefined : among(synced()).id;
      story.push(`the place of ${lost === undefined ? "every folder" : fake.mailbox.folders.get(lost)!.name} is lost`);
      fake.delta.expire(lost);
    } else if (dice < 0.9) {
      fake.failNext(1 + Math.floor(random() * 3), among([{ status: 503 }, { drop: "before" as const }, { drop: "after" as const }, { status: 429, retryAfter: 2 }]));
      await once(5).catch((error: Error) => assert.match(error.name, /^Graph|Unavailable$/, `seed ${seed}: ${error.stack}`));
      fake.clearFaults();
      story.push("a sync that may fail");
    } else {
      story.push("sync");
      await once(1 + Math.floor(random() * 6));
    }
    clock.pass(Math.floor(random() * random() * 14 * HOUR));
  }

  // Everything settles: with many folders it takes a few visits to look at each, and the folders are read again.
  const settle = async () => {
    for (let visits = 0; visits < 8; visits++) {
      clock.pass(4 * HOUR);
      for (let calls = 0; await once(4); calls++) assert.ok(calls < 200, `seed ${seed}: the sync doesn't end`);
    }
  };
  await settle();
  if (missesReturns) {
    // Nothing can tell what Microsoft leaves out then; a message's next change puts it right.
    for (const message of fake.mailbox.all()) fake.mailbox.setRead(message, !message.isRead);
    await settle();
  }
  const told = `seed ${seed}: ${story.join("; ")}`;
  const expected = new Map(fake.mailbox.all().filter(({ isDraft }) => !isDraft).map((message) => [message.id, message]));
  for (const [ref, message] of server.mail) {
    const real = expected.get(ref);
    assert.ok(real, `held, but not in the mailbox: ${message.subject}. ${told}`);
    const place = placeIn(fake, real.folder);
    assert.ok(place !== null, `held, but nowhere that is synced: ${message.subject}. ${told}`);
    assert.deepEqual(
      [message.seen, message.placement.inInbox, message.placement.trashed, message.placement.spam, message.placement.category],
      [real.isRead, place === "inbox", place === "trash", place === "spam", real.categories.includes("Usual Mail/Receipts") ? "receipt" : null], `${name(real)}. ${told}`,
    );
  }
  for (const [ref, message] of expected) {
    const place = placeIn(fake, message.folder);
    const inWindow = Math.floor(message.received / 1000) >= Math.floor(since / 1000);
    if (place !== null && place !== "trash" && place !== "spam" && inWindow) assert.ok(server.mail.has(ref), `in the mailbox, but not held: ${name(message)}. ${told}`);
  }
}
