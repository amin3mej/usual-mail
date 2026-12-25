/**
 * What is said of changes that an IMAP server refuses, or carries out without the answer ever arriving: what was moved
 * is known to have moved, under its new ref, and nothing is copied twice.
 */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import type { ProviderOp, ProviderOpResult } from "@usualmail/core";
import { decodeRef } from "../../src/imap/cursor.ts";
import { NO_KEYWORDS_NOTE } from "../../src/imap/move.ts";
import { applyTracked, plainMessage, syncAll, type SyncResult } from "../../src/testing/index.ts";
import { BARE, hoodiecrowHarness, MODERN, USER, type HoodiecrowServer, type ServerProfile } from "./servers.ts";

const ARCHIVE = { op: "place", inInbox: false, category: null, screened: false } as const;

type Harness = Awaited<ReturnType<typeof hoodiecrowHarness>>;
type Handler = ReturnType<HoodiecrowServer["getCommandHandler"]>;
type Connection = { send(...answer: unknown[]): void; socket: { destroy(): void } };

async function withMails(profile: ServerProfile, count: number, work: (at: { h: Harness; state: SyncResult; refs: string[]; apply: (ops: ProviderOp[]) => Promise<ProviderOpResult[]> }) => Promise<void>, messageId = (i: number) => `offer-${i}@fernhill.example`): Promise<void> {
  const h = await hoodiecrowHarness(profile);
  try {
    for (let i = 0; i < count; i++) await h.deliver(plainMessage({ from: "Fernhill <deals@fernhill.example>", to: USER, subject: `Offer ${i}`, messageId: messageId(i) }).raw);
    const state = await syncAll(h.provider, null);
    const refs = [...state.view.values()].sort((a, b) => decodeRef(a.ref)!.uid - decodeRef(b.ref)!.uid).map(({ ref }) => ref);
    await work({ h, state, refs, apply: (ops) => applyTracked(h.provider, state, ops) });
  } finally {
    await h.close();
  }
}

/** Carries out the next `command`, then drops the connection in place of an answer. */
function loseAnswer(server: HoodiecrowServer, command: string, change: (set: string) => string = (set) => set): void {
  const handler = server.getCommandHandler(command);
  server.setCommandHandler(command, ((connection, parsed, data, callback) => {
    server.setCommandHandler(command, handler);
    const { send, socket } = connection as unknown as Connection;
    (connection as unknown as Connection).send = () => {};
    const set = parsed.attributes![0]!;
    set.value = change(String(set.value));
    return handler(connection, parsed, data, (() => {
      (connection as unknown as Connection).send = send;
      socket.destroy();
      (callback as () => void)();
    }) as typeof callback);
  }) as Handler);
}

/** Answers every `command` with NO. */
function refuse(server: HoodiecrowServer, command: string): void {
  server.setCommandHandler(command, ((connection, parsed, data, callback) => {
    (connection as unknown as Connection).send({ tag: (parsed as { tag?: string }).tag, command: "NO", attributes: [{ type: "TEXT", value: "Not now" }] }, `${command} FAIL`, parsed, data);
    return (callback as () => void)();
  }) as Handler);
}

/** How many mails each folder holds, as a sync from nothing finds them. */
async function folders(h: Harness): Promise<Record<string, number>> {
  const provider = h.reopen!({});
  try {
    const counts: Record<string, number> = {};
    for (const { ref } of (await syncAll(provider, null)).view.values()) counts[decodeRef(ref)!.path] = (counts[decodeRef(ref)!.path] ?? 0) + 1;
    return counts;
  } finally {
    await provider.close();
  }
}

describe("IMAP, a move whose answer never came", () => {
  it("counts as moved, each mail under its new ref", async () => {
    await withMails(MODERN, 30, async ({ h, state, refs, apply }) => {
      loseAnswer(h.server, "UID MOVE");
      const results = await apply(refs.map((ref) => ({ ...ARCHIVE, ref, stack: "reply_later" })));
      assert.ok(results.every((result) => result.ok && result.ref && !result.note), JSON.stringify(results.find((result) => !result.ok)));
      assert.deepEqual(await folders(h), { Archive: 30 });
      const next = await syncAll(h.provider, state);
      assert.deepEqual([next.upserted, next.unknownChanged], [[], []]);
      assert.ok([...next.view.values()].every((message) => message.placement.stack === "reply_later"));
    });
  });

  it("goes on with those it didn't reach", async () => {
    await withMails(MODERN, 9, async ({ h, refs, apply }) => {
      loseAnswer(h.server, "UID MOVE", () => refs.slice(0, 4).map((ref) => decodeRef(ref)!.uid).join(","));
      const results = await apply(refs.map((ref) => ({ op: "trash", ref })));
      assert.ok(results.every((result) => result.ok && result.ref));
      assert.equal(new Set(results.map((result) => result.ref)).size, 9);
      assert.deepEqual(await folders(h), { Trash: 9 });
    });
  });

  it("loses neither of two copies of one mail when it reached only the first", async () => {
    // One came straight, one through a list: nothing in Archive says which of them arrived.
    const sameId = (i: number) => (i < 2 ? "both@fernhill.example" : `offer-${i}@fernhill.example`);
    for (const reached of [[0], [0, 2]]) {
      await withMails(MODERN, 4, async ({ h, refs, apply }) => {
        loseAnswer(h.server, "UID MOVE", () => reached.map((i) => decodeRef(refs[i]!)!.uid).join(","));
        const results = await apply(refs.map((ref) => ({ ...ARCHIVE, ref })));
        assert.deepEqual(await folders(h), { Archive: 4 }, `reached ${reached}`);
        // The one that had gone is no longer where it was asked for; the next sync brings its new place.
        assert.deepEqual(results.map((result) => result.ok), [false, true, true, true]);
      }, sameId);
    }
  });

  it("on a server that copies and then deletes, leaves one copy", async () => {
    for (const [command, name] of [["UID COPY", "after the copy"], ["UID STORE", "after the mark"]] as const) {
      await withMails(BARE, 9, async ({ h, refs, apply }) => {
        loseAnswer(h.server, command);
        const results = await apply(refs.map((ref) => ({ ...ARCHIVE, ref })));
        assert.ok(results.every((result) => result.ok && result.ref), `${name}: ${JSON.stringify(results[0])}`);
        assert.deepEqual(await folders(h), { "INBOX.Archive": 9 }, name);
      });
    }
  });

  it("copied and not let go of, a mail is said to have failed and isn't copied again", async () => {
    await withMails(BARE, 9, async ({ h, refs, apply }) => {
      refuse(h.server, "EXPUNGE");
      const results = await apply(refs.map((ref) => ({ ...ARCHIVE, ref })));
      assert.ok(results.every((result) => !result.ok && /copied the message to INBOX\.Archive but refused to take it out of INBOX\.$/.test(result.error!)), JSON.stringify(results[0]));
      assert.deepEqual(await folders(h), { INBOX: 9, "INBOX.Archive": 9 });
    });
  });

  it("mail that came to the folder meanwhile, or can't be told apart, isn't taken for it", async () => {
    await withMails(BARE, 3, async ({ h, refs, apply }) => {
      await apply([{ ...ARCHIVE, ref: refs[0]! }]);
      const copy = h.server.getCommandHandler("UID COPY");
      h.server.setCommandHandler("UID COPY", ((connection, parsed) => {
        h.server.setCommandHandler("UID COPY", copy);
        h.server.appendMessage("INBOX.Archive", [], new Date(), plainMessage({ from: "Bo <bo@people.example>", to: USER, subject: "Another" }).raw);
        (connection as unknown as Connection).socket.destroy();
        return undefined as never;
      }) as Handler);
      const results = await apply(refs.slice(1).map((ref) => ({ ...ARCHIVE, ref })));
      assert.deepEqual(results.map(({ ok }) => ok), [true, true], "asked again, since nothing of it was done");
      assert.deepEqual(await folders(h), { "INBOX.Archive": 4 });
    });
    // Refused each time, with something new there each time: said, not asked for ever.
    await withMails(BARE, 3, async ({ h, refs, apply }) => {
      await apply([{ ...ARCHIVE, ref: refs[0]! }]);
      let asked = 0;
      h.server.setCommandHandler("UID COPY", ((connection, parsed, data, callback) => {
        if (++asked > 10) throw new Error("Asked for ever");
        h.server.appendMessage("INBOX.Archive", [], new Date(), plainMessage({ from: "Bo <bo@people.example>", to: USER, subject: `Another ${asked}` }).raw);
        (connection as unknown as Connection).send({ tag: (parsed as { tag?: string }).tag, command: "NO", attributes: [{ type: "TEXT", value: "Not now" }] }, "UID COPY FAIL", parsed, data);
        return (callback as () => void)();
      }) as Handler);
      const results = await apply(refs.slice(1).map((ref) => ({ ...ARCHIVE, ref })));
      assert.deepEqual(results.map(({ error }) => error), Array(2).fill("The server refused to move the message to INBOX.Archive."));
      assert.equal(asked, 3, "together, then each alone");
    });
  });
});

describe("IMAP, a flag the server refuses", () => {
  it("is refused, not taken for done", async () => {
    await withMails(MODERN, 3, async ({ h, refs, apply }) => {
      refuse(h.server, "UID STORE");
      for (const seen of [true, false]) {
        const results = await apply(refs.map((ref) => ({ op: "seen", ref, seen })));
        assert.deepEqual(results.map(({ error }) => error), refs.map(() => `The server refused to mark the message as ${seen ? "read" : "unread"}.`));
      }
      const stacked = await apply(refs.map((ref) => ({ ...ARCHIVE, ref, inInbox: true, stack: "reply_later" })));
      assert.deepEqual(stacked, refs.map((ref) => ({ ok: true, ref, note: NO_KEYWORDS_NOTE })));
      const moved = await apply(refs.map((ref) => ({ ...ARCHIVE, ref, stack: "reply_later" })));
      assert.ok(moved.every(({ ok, note }) => ok && note === NO_KEYWORDS_NOTE));
    });
  });

  it("goes through on a new connection when the old one dropped", async () => {
    await withMails(MODERN, 3, async ({ h, refs, apply }) => {
      loseAnswer(h.server, "UID STORE");
      assert.ok((await apply(refs.map((ref) => ({ op: "seen", ref, seen: true })))).every(({ ok }) => ok));
    });
  });
});
