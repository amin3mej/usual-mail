/**
 * Many changes in one `apply` against hoodiecrow: messages of a folder that change alike go a hundred in a command, each
 * one's answer and new ref stay its own, one that is gone or refused doesn't stop the others, and the mailbox ends up as
 * when every change goes alone. On a current server, an old one that says no new UIDs, and one without keywords.
 */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { STACKS, type ProviderOp, type ProviderOpResult } from "@usualmail/core";
import { applyTracked, plainMessage, syncAll, type SyncResult } from "../../src/testing/index.ts";
import { decodeRef, encodeRef } from "../../src/imap/cursor.ts";
import { NO_KEYWORDS_NOTE } from "../../src/imap/move.ts";
import { deleteByMessageId, BARE, hoodiecrowHarness, MODERN, NO_KEYWORDS, USER, type HoodiecrowServer, type ServerProfile } from "./servers.ts";

const ARCHIVE = { op: "place", inInbox: false, category: null, screened: false } as const;
const STALE = "The message is no longer where Usual Mail last saw it. Sync again.";

type Harness = Awaited<ReturnType<typeof hoodiecrowHarness>>;
type Handler = ReturnType<HoodiecrowServer["getCommandHandler"]>;

/** A mailbox with `count` mails, synced; `refs` and `subject` follow the changes made through `apply`. */
async function withMails(profile: ServerProfile, count: number, work: (at: {
  h: Harness; state: SyncResult; refs: () => string[]; apply: (ops: ProviderOp[]) => Promise<ProviderOpResult[]>;
}) => Promise<void>): Promise<void> {
  const h = await hoodiecrowHarness(profile);
  try {
    for (let i = 0; i < count; i++) {
      await h.deliver(plainMessage({ from: "Fernhill <deals@fernhill.example>", to: USER, subject: `Offer ${i}`, messageId: `offer-${i}@fernhill.example` }).raw);
    }
    const state = await syncAll(h.provider, null);
    const bySubject = () => new Map([...state.view.values()].map((message) => [message.subject, message.ref]));
    await work({ h, state, refs: () => Array.from({ length: count }, (_, i) => bySubject().get(`Offer ${i}`)!), apply: (ops) => applyTracked(h.provider, state, ops) });
  } finally {
    await h.close();
  }
}

/** Counts the commands the server is given from now on, by name. */
function counting(server: HoodiecrowServer, names: string[]): Record<string, number> {
  const counts: Record<string, number> = {};
  for (const name of names) {
    const handler = server.getCommandHandler(name);
    if (!handler) continue;
    server.setCommandHandler(name, (...args) => {
      counts[name] = (counts[name] ?? 0) + 1;
      return handler(...args);
    });
  }
  return counts;
}

/** Answers `command` with NO whenever its set holds this UID. */
function refuse(server: HoodiecrowServer, command: string, uid: number): void {
  const handler = server.getCommandHandler(command);
  const hooked: Handler = (connection, parsed, data, callback) => {
    const set = String(parsed.attributes?.[0]?.value ?? "");
    const holds = set.split(",").some((part) => {
      const [first, last = first] = part.split(":").map(Number);
      return uid >= first! && uid <= last!;
    });
    if (!holds) return handler(connection, parsed, data, callback);
    const { tag } = parsed as { tag?: string };
    (connection as { send(answer: object, ...more: unknown[]): void }).send({ tag, command: "NO", attributes: [{ type: "TEXT", value: "Message is on hold" }] }, `${command} FAIL`, parsed, data);
    return (callback as () => void)();
  };
  server.setCommandHandler(command, hooked);
}

/** The mailbox as another sync from nothing finds it: each mail's folder, flag and stack. */
async function mailbox(h: Harness): Promise<Map<string, string>> {
  const provider = h.reopen!({});
  try {
    const fresh = await syncAll(provider, null);
    return new Map([...fresh.view.values()].map((message) => [message.subject, `${decodeRef(message.ref)!.path} ${message.seen ? "read" : "unread"} ${message.placement.stack ?? "-"}`]));
  } finally {
    await provider.close();
  }
}

for (const profile of [MODERN, BARE, NO_KEYWORDS]) {
  describe(`IMAP, many changes at once (${profile.name})`, () => {
    it("moves and flags hundreds in a few commands, each answered with where it is now", async () => {
      await withMails(profile, 130, async ({ h, state, refs, apply }) => {
        const counts = counting(h.server, ["UID MOVE", "UID COPY", "UID STORE", "UID FETCH", "UID SEARCH", "SELECT", "STATUS"]);
        const read = await apply(refs().map((ref) => ({ op: "seen", ref, seen: true })));
        assert.deepEqual(read, refs().map((ref) => ({ ok: true, ref })));
        assert.equal(counts["UID STORE"], 2, "a hundred at a time");
        const before = refs();
        const moved = await apply(before.map((ref) => ({ ...ARCHIVE, ref })));
        assert.ok(moved.every((result) => result.ok && result.ref), JSON.stringify(moved.find((result) => !result.ok)));
        assert.equal(new Set(moved.map((result) => result.ref)).size, 130);
        assert.equal(counts["UID MOVE"] ?? counts["UID COPY"], 2);
        assert.ok(before.every((ref) => !refs().includes(ref)));

        // The refs are the right ones: a sync finds each mail under its own, and has nothing to fetch again.
        const next = await syncAll(h.provider, state);
        assert.deepEqual([next.upserted, next.unknownChanged], [[], []]);
        const now = await mailbox(h);
        assert.equal(now.size, 130);
        assert.equal(new Set(now.values()).size, 1, [...new Set(now.values())].join("; "));
        for (const message of next.view.values()) assert.match(message.subject, /^Offer \d+$/);

        const trashed = await apply(refs().map((ref) => ({ op: "trash", ref })));
        assert.ok(trashed.every((result) => result.ok && result.ref));
        const back = await apply(refs().map((ref) => ({ ...ARCHIVE, op: "untrash", ref, inInbox: true })));
        assert.ok(back.every((result) => result.ok && decodeRef(result.ref!)!.path === "INBOX"));
        assert.deepEqual(new Set((await mailbox(h)).values()), new Set(["INBOX read -"]));
      });
    });

    it("one that is gone says so, and the others go on", async () => {
      await withMails(profile, 12, async ({ h, refs, apply }) => {
        await deleteByMessageId(h.login!, "offer-4@fernhill.example");
        const results = await apply(refs().map((ref) => ({ ...ARCHIVE, ref })));
        assert.deepEqual(results.map((result) => result.error ?? null), refs().map((_, i) => (i === 4 ? STALE : null)));
        const flagged = await apply(refs().map((ref) => ({ op: "seen", ref, seen: true })));
        assert.deepEqual(flagged.map((result) => result.ok), refs().map((_, i) => i !== 4));
        assert.equal((await mailbox(h)).size, 11);
      });
    });

    it("one the server refuses fails alone, in the server's words", async () => {
      await withMails(profile, 6, async ({ h, refs, apply }) => {
        const uid = decodeRef(refs()[2]!)!.uid;
        refuse(h.server, h.server.getCommandHandler("UID MOVE") ? "UID MOVE" : "UID COPY", uid);
        const results = await apply(refs().map((ref) => ({ ...ARCHIVE, ref })));
        assert.deepEqual(results.map((result) => result.ok), [true, true, false, true, true, true]);
        assert.match(results[2]!.error!, /on hold|refused to move/);
        assert.deepEqual([...await mailbox(h)].filter(([, place]) => place.startsWith("INBOX ")).map(([subject]) => subject), ["Offer 2"]);
      });
    });

    it("a stack for many goes with them, or each says the folder can't keep it", async () => {
      await withMails(profile, 9, async ({ h, refs, apply }) => {
        const stacks = async () => [...await mailbox(h)].sort(([a], [b]) => a.localeCompare(b)).map(([, place]) => place.split(" ").at(-1));
        const first = refs().slice(0, 6);
        // Where they are: the third server's INBOX takes no keywords.
        const kept = await apply(first.map((ref) => ({ ...ARCHIVE, ref, inInbox: true, stack: "reply_later" })));
        assert.deepEqual(kept, first.map((ref) => ({ ok: true, ref, ...(!profile.keywords && { note: NO_KEYWORDS_NOTE }) })));
        assert.deepEqual(await stacks(), refs().map((_, i) => (i < 6 && profile.keywords ? "reply_later" : "-")));
        // Elsewhere: its archive, which was made for this, does, so what INBOX couldn't keep is set there.
        const moved = await apply(refs().map((ref, i) => ({ ...ARCHIVE, ref, ...(i < 6 && { stack: "reply_later" as const }) })));
        assert.ok(moved.every((result) => result.ok && result.ref && !result.note), JSON.stringify(moved[0]));
        assert.deepEqual(await stacks(), refs().map((_, i) => (i < 6 ? "reply_later" : "-")));
        // One has the other stack already: only what differs is written, and all end up alike.
        await apply([{ ...ARCHIVE, ref: refs()[0]!, stack: "set_aside" }]);
        assert.ok((await apply(refs().map((ref) => ({ ...ARCHIVE, ref, stack: "set_aside" })))).every((result) => result.ok));
        assert.deepEqual(await stacks(), refs().map(() => "set_aside"));
        await apply(refs().map((ref) => ({ ...ARCHIVE, ref })));
        assert.deepEqual(await stacks(), refs().map(() => "-"));
      });
    });

    it("leaves the mailbox as it would be with every change asked for alone", async () => {
      let seed = 11;
      const random = (below: number) => {
        seed = (seed * 1_103_515_245 + 12_345) % 2 ** 31;
        return Math.floor((seed / 2 ** 31) * below);
      };
      const opFor = (ref: string): ProviderOp => {
        const kind = random(9);
        if (kind < 3) return { op: "seen", ref, seen: random(3) > 0 };
        if (kind < 5) return { op: "trash", ref };
        const screened = random(6) === 0;
        const category = !screened && random(2) ? (["newsletter", "receipt"] as const)[random(2)]! : null;
        return { op: kind < 7 ? "place" : "untrash", ref, inInbox: !screened && !category && random(2) === 0, category, screened, ...(random(4) === 0 && { stack: STACKS[random(2)]! }) };
      };
      await withMails(profile, 24, async (together) => {
        await withMails(profile, 24, async (alone) => {
          for (let round = 0; round < 4; round++) {
            const alike = opFor("");
            const each = Array.from({ length: 24 }, (_, index) => ({ index, op: random(3) ? alike : opFor("") }));
            const refs = together.refs();
            const results = await together.apply(each.map(({ index, op }) => ({ ...op, ref: refs[index]! })));
            assert.ok(results.every((result) => result.ok), JSON.stringify(results.find((result) => !result.ok)));
            for (const { index, op } of each) await alone.apply([{ ...op, ref: alone.refs()[index]! }]);
            const [ours, theirs] = await Promise.all([mailbox(together.h), mailbox(alone.h)]);
            assert.deepEqual([...ours].sort(), [...theirs].sort(), `round ${round}`);
          }
        });
      });
    });
  });
}

describe("IMAP, many changes at once", () => {
  it("copies of one mail each keep a ref of their own on a server that says no new UIDs", async () => {
    const h = await hoodiecrowHarness(BARE);
    try {
      for (let i = 0; i < 3; i++) await h.deliver(plainMessage({ from: "Bo <bo@people.example>", to: USER, subject: "Same", messageId: "same@people.example" }).raw);
      const nameless = plainMessage({ from: "Bo <bo@people.example>", to: USER, subject: "No id" });
      await h.deliver(nameless.raw.replace(/^Message-ID:.*\r\n/im, ""));
      const state = await syncAll(h.provider, null);
      const all = [...state.view.values()].sort((a, b) => decodeRef(a.ref)!.uid - decodeRef(b.ref)!.uid);
      const results = await applyTracked(h.provider, state, all.map(({ ref }) => ({ ...ARCHIVE, ref })));
      const uids = results.slice(0, 3).map((result) => decodeRef(result.ref!)!.uid);
      assert.deepEqual([...uids].sort((a, b) => a - b), uids, "in the order they were in");
      assert.equal(new Set(uids).size, 3);
      assert.deepEqual(results[3], { ok: true }, "without a Message-ID it can't be told apart: the next sync brings it");
    } finally {
      await h.close();
    }
  });

  it("where the server says the new UIDs, mail without a Message-ID keeps a ref too", async () => {
    const h = await hoodiecrowHarness(MODERN);
    try {
      for (let i = 0; i < 3; i++) await h.deliver(plainMessage({ from: "Bo <bo@people.example>", to: USER, subject: `No id ${i}` }).raw.replace(/^Message-ID:.*\r\n/im, ""));
      const state = await syncAll(h.provider, null);
      const results = await applyTracked(h.provider, state, [...state.view.keys()].map((ref) => ({ ...ARCHIVE, ref })));
      assert.equal(new Set(results.map((result) => result.ref ?? "none")).size, 3);
      const next = await syncAll(h.provider, state);
      assert.deepEqual([next.upserted, next.unknownChanged], [[], []]);
    } finally {
      await h.close();
    }
  });

  it("a mail taken away right after it moved isn't mistaken for an older copy", async () => {
    const h = await hoodiecrowHarness(BARE);
    try {
      const copy = plainMessage({ from: "Bo <bo@people.example>", to: USER, subject: "Same", messageId: "same@people.example" }).raw;
      const archive = async () => {
        await h.deliver(copy);
        const { view } = await syncAll(h.provider, null);
        const { ref } = [...view.values()].find((message) => message.placement.inInbox)!;
        return (await h.provider.apply([{ ...ARCHIVE, ref }]))[0]!;
      };
      const first = await archive();
      const { path } = decodeRef(first.ref!)!;
      const copying = h.server.getCommandHandler("UID COPY");
      h.server.setCommandHandler("UID COPY", (connection, parsed, data, callback) =>
        copying(connection, parsed, data, () => {
          h.server.getMailbox(path)!.messages.pop();
          (callback as () => void)();
        }));
      assert.deepEqual(await archive(), { ok: true }, "where it is now isn't known");
    } finally {
      await h.close();
    }
  });

  it("a ref from before the folder was made anew is refused, and the mail that has its number now is left alone", async () => {
    await withMails(MODERN, 4, async ({ h, refs }) => {
      const old = (ref: string) => encodeRef({ ...decodeRef(ref)!, uidValidity: "7" });
      const [first, second, third, fourth] = refs() as [string, string, string, string];
      const results = await h.provider.apply([old(first), second, third, old(fourth)].map((ref) => ({ op: "trash", ref })));
      assert.deepEqual(results.map((result) => result.error ?? null), [STALE, null, null, STALE]);
      assert.deepEqual([...await mailbox(h)].filter(([, place]) => place.startsWith("INBOX ")).map(([subject]) => subject).sort(), ["Offer 0", "Offer 3"]);
    });
  });

  it("what is in the trash already stays as it is", async () => {
    await withMails(MODERN, 3, async ({ h, refs, apply }) => {
      await apply([{ op: "trash", ref: refs()[1]! }]);
      const [first, second, third] = refs() as [string, string, string];
      const counts = counting(h.server, ["UID MOVE", "UID COPY"]);
      const results = await apply([first, second, third].map((ref) => ({ op: "trash", ref })));
      assert.deepEqual(results.map((result) => result.ok), [true, true, true]);
      assert.equal(results[1]!.ref, second);
      assert.deepEqual(counts, { "UID MOVE": 1 }, "the other two");
      assert.deepEqual(new Set([...(await mailbox(h)).values()].map((place) => place.split(" ")[0])), new Set(["Trash"]));
    });
  });

  it("a flag and a move on the same mails go one after the other", async () => {
    await withMails(MODERN, 7, async ({ h, refs, apply }) => {
      const before = refs();
      const results = await h.provider.apply([
        ...before.map((ref) => ({ op: "seen", ref, seen: true }) as const),
        ...before.map((ref) => ({ ...ARCHIVE, ref }) as const),
      ]);
      assert.ok(results.every((result) => result.ok));
      assert.deepEqual(results.slice(0, 7).map((result) => result.ref), before);
      assert.deepEqual(new Set((await mailbox(h)).values()), new Set(["Archive read -"]));
      assert.equal((await apply([])).length, 0);
    });
  });

  it("refs that aren't this mailbox's, or ask for two folders, fail without stopping the rest", async () => {
    await withMails(MODERN, 3, async ({ h, refs, apply }) => {
      const results = await apply([
        { ...ARCHIVE, ref: refs()[0]! },
        { ...ARCHIVE, ref: "nonsense" },
        { ...ARCHIVE, ref: refs()[1]!, inInbox: true, category: "receipt" },
        { ...ARCHIVE, ref: refs()[2]! },
      ]);
      assert.deepEqual(results.map((result) => result.ok), [true, false, false, true]);
      assert.equal([...(await mailbox(h)).values()].filter((place) => place.startsWith("Archive")).length, 2);
    });
  });

  it("a server that has gone fails them all at once, without a try for each", async () => {
    await withMails(MODERN, 120, async ({ h, refs }) => {
      const connections = (h.server as unknown as { connections: Set<{ socket?: { destroy(): void } }> }).connections;
      let tries = 0;
      (h.server as unknown as { server: { on(event: string, listener: (socket: { destroy(): void }) => void): void } }).server.on("connection", (socket) => {
        tries++;
        socket.destroy();
      });
      for (const { socket } of [...connections]) socket?.destroy();
      const results = await h.provider.apply(refs().map((ref) => ({ ...ARCHIVE, ref })));
      assert.ok(results.every((result) => !result.ok && result.error), JSON.stringify(results[0]));
      assert.ok(tries <= 4, `${tries} connections tried for 120 messages`);
    });
  });
});
