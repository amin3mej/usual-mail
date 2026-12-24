/** The Outlook sync cursor: it comes back as it was, stays small, and one that isn't whole is refused. */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { append, countOf, decodeOutlookCursor, encodeOutlookCursor, hashOf, holds, unmark, without, type OutlookCursor } from "../../src/outlook/cursor.ts";

const START = "AQMkADAwATM0MDAAMS1hYjc0LWUwZTMtMDACLTAwCgAuAAADsa2dTMI";
const id = (end: string) => `${START}${end}AAA=`;
/** A link as Microsoft's examples write one, with the folder's id in it. */
const link = (folder: string, token: string) => `/me/mailfolders('${folder}')/messages/delta?$deltatoken=${token}`;

const FULL: OutlookCursor = {
  since: "2026-02-01T00:00:00Z",
  boundary: 1_772_400_000,
  next: 1_772_403_600,
  foldersAt: 1_772_490_000,
  folders: [
    { id: id("Inbox/1"), role: "inbox", main: true, link: link(id("Inbox/1"), "abc"), from: 1_769_904_000, given: 4200, walk: link(id("Inbox/1"), "walk"), ready: true },
    { id: id("Sent+2"), role: "sent", main: true, link: link(encodeURIComponent(id("Sent+2")), "def"), toured: true },
    { id: id("Bin3"), role: "trash", main: true, baseline: true },
    { id: id("Junk4"), role: "spam", main: true },
    { id: id("Own5"), role: "trash", link: link(id("Own5"), "old"), old: 2 },
    { id: id("Own5"), role: "other", whole: true },
  ],
  listing: { again: true, from: 1_770_000_000, at: 1_772_300_000, same: hashOf("a") + hashOf("b"), sent: 12, total: 30, placed: 1_772_489_940, boundary: 1_772_400_000 },
  due: [0, 2, 5],
  tour: 1_772_490_001,
  carried: ["!?^AAkLater=", "AAkPlain="],
  check: [{ id: "AAkBin=", role: "trash" }, { id: "AAkMoved=", role: "inbox", during: true }],
  sent: hashOf("x") + hashOf("y"),
  removed: hashOf("z"),
};

describe("the Outlook cursor", () => {
  it("comes back as it was, full or bare", () => {
    assert.deepEqual(decodeOutlookCursor(encodeOutlookCursor(FULL)), FULL);
    const bare: OutlookCursor = { boundary: 1, foldersAt: 2, folders: [] };
    assert.deepEqual(decodeOutlookCursor(encodeOutlookCursor(bare)), bare);
  });

  it("gives links back exactly as they came, whatever is in them", () => {
    const own = id("a+b/c=");
    const links = [
      link(own, "x"), link(encodeURIComponent(own), "x"), link(own, "with*star~and$&$1"), link(encodeURIComponent(own), `twice${own}`), link("another", "none"),
      `/me/mailFolders/*/messages/delta?${own}`, `/~/${encodeURIComponent(own)}/~`, `/${own}`,
    ];
    for (const one of links) {
      const cursor: OutlookCursor = { boundary: 1, foldersAt: 2, folders: [{ id: own, role: "other", link: one, walk: one }] };
      assert.deepEqual(decodeOutlookCursor(encodeOutlookCursor(cursor)), cursor, one);
    }
  });

  it("holds each folder's id once, and what they share only once for all", () => {
    for (const form of [(folder: string) => folder, encodeURIComponent]) {
      const folders = Array.from({ length: 100 }, (_, i) => {
        const own = id(`Folder${i}+/`);
        return { id: own, role: "other" as const, link: link(form(own), "t".repeat(300)) };
      });
      const text = encodeOutlookCursor({ boundary: 1, foldersAt: 2, folders });
      assert.equal(text.split(START).length - 1, 1);
      assert.ok(text.length < 100 * 400, `${text.length} characters`);
    }
  });

  it("another provider's, or a damaged one, is refused", () => {
    assert.throws(() => decodeOutlookCursor("gmail1.abc"), /doesn't belong to an Outlook inbox/);
    const whole = JSON.parse(encodeOutlookCursor(FULL).slice("outlook1.".length)) as Record<string, unknown> & { f: Array<Record<string, unknown>>; l: Record<string, unknown> };
    const [first, ...others] = whole.f;
    const damaged: unknown[] = [
      null, 5, [], {}, { ...whole, v: 2 }, { ...whole, b: "1" }, { ...whole, b: 1.5 }, { ...whole, s: "yesterday" }, { ...whole, a: null }, { ...whole, p: 7 }, { ...whole, f: {} },
      { ...whole, f: [null, ...others] }, { ...whole, f: [{ ...first, r: "x" }] }, { ...whole, f: [{ ...first, m: 2 }, ...others] }, { ...whole, f: [{ ...first, n: -1 }, ...others] },
      // The token is sent only to Graph: a link is a path, never another address.
      ...["https://elsewhere.example/x", "//elsewhere.example/x", "*//elsewhere.example/x", "~https://elsewhere.example", "x", ""].map((l) => ({ ...whole, f: [{ ...first, l }, ...others] })),
      { ...whole, d: [6] }, { ...whole, d: [-1] }, { ...whole, d: "0" }, { ...whole, c: [""] }, { ...whole, n: [5] }, { ...whole, n: [""] }, { ...whole, n: ["xAAk="] }, { ...whole, n: ["i^"] }, { ...whole, k: "short" }, { ...whole, x: "with space" },
      { ...whole, l: null }, { ...whole, l: { ...whole.l, n: -1 } }, { ...whole, l: { ...whole.l, s: undefined } }, { ...whole, l: { ...whole.l, h: "x" } },
    ];
    for (const data of damaged) assert.throws(() => decodeOutlookCursor(`outlook1.${JSON.stringify(data)}`), /cursor is damaged/, JSON.stringify(data));
    assert.throws(() => decodeOutlookCursor("outlook1.{"), /cursor is damaged/);
  });
});

describe("the hashes in it", () => {
  const [a, b, c] = ["a", "b", "c"].map(hashOf) as [string, string, string];

  it("are eight characters each, the oldest dropped first, one that comes again put last", () => {
    let list: string | undefined;
    for (const hash of [a, b, a, c]) list = append(list, hash, 2);
    assert.equal(list, a + c);
    assert.equal(countOf(list), 2);
    assert.equal(append(a + b, a, 5), b + a);
    assert.equal(without(a + b, a), b);
    assert.equal(without(a, a), undefined);
    assert.equal(countOf(undefined), 0);
  });

  it("are found whole, never across two", () => {
    assert.ok(holds(a + b, b));
    assert.ok(!holds(a + b, (a + b).slice(4, 12)));
    assert.equal(without(a + b, (a + b).slice(4, 12)), a + b);
    assert.ok(!holds(undefined, a));
  });
});

it("an id's marks come off it, each telling its own", () => {
  assert.deepEqual(unmark("!?^AAk!x="), { id: "AAk!x=", whole: true, tried: true, elsewhere: true });
  assert.deepEqual(unmark("AAk="), { id: "AAk=", whole: false, tried: false, elsewhere: false });
});
