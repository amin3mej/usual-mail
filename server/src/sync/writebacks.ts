// Writing back: what the server changed, sent to each inbox's provider in that inbox's own queue (docs/contract-sync.md,
// "Write-back"). What is sent is what differs when a run begins (writeback.ts), so however many actions wait for it, one
// run carries them all out; what the provider refuses is put back thread by thread, on the record of each action that
// asked for it.

import type { MailProvider, ProviderOpResult } from "@usualmail/core";
import { and, eq } from "drizzle-orm";
import { threads } from "../db/index.ts";
import type { Ctx, WriteBackTask } from "../service/context.ts";
import { noteRecord } from "../service/records.ts";
import { failRecord, failUndo } from "../service/refusals.ts";
import { askedOf } from "../service/state.ts";
import { getInbox } from "../service/store.ts";
import { inTurns } from "../service/turns.ts";
import { errorMessage, unique, type WorkQueues } from "../util.ts";
import { planOps, recordResults, type Phase, type PlannedOp, type Refused } from "./writeback.ts";

/** How many changes go to a provider together: what went through is stored after each part, and a pause waits for one. */
const CHANGES_AT_ONCE = 1_000;
/**
 * How many threads are compared with the mailbox together. After a start the whole inbox is, which held at once took
 * more memory than a Durable Object has from about 30,000 mails on (the review of 2026-12-25).
 */
const THREADS_AT_ONCE = 500;

/** What writing back needs of the engine. */
export interface Connections {
  provider(inboxId: string): Promise<MailProvider>;
  /** Whether the inbox is being closed: paused, removed, given new credentials, or the server stopping. */
  closing(inboxId: string): boolean;
  /** A sign that the inbox's work goes on (watch.ts), since a long write-back delays its syncs. */
  alive(inboxId: string): void;
}

export class WriteBacks {
  readonly #ctx: Ctx;
  readonly #queues: WorkQueues;
  readonly #engine: Connections;
  /** Asked for and not begun, in order: the next run of each inbox takes all of its. */
  readonly #waiting = new Map<string, WriteBackTask[]>();
  /**
   * Held while their inbox is paused, in order. They run after the inbox's first good sync once it is resumed, so a
   * refusal then still fails their records. Kept in memory: after a restart the repair sends the differences instead.
   */
  readonly #held = new Map<string, WriteBackTask[]>();

  constructor(ctx: Ctx, queues: WorkQueues, engine: Connections) {
    this.#ctx = ctx;
    this.#queues = queues;
    this.#engine = engine;
  }

  /** Queues it with the inbox's syncs, or with the write-backs that already wait there. */
  ask(task: WriteBackTask): void {
    const { inboxId } = task;
    const waiting = this.#waiting.get(inboxId);
    if (waiting) {
      waiting.push(task);
      return;
    }
    this.#waiting.set(inboxId, [task]);
    void this.#queues.enqueue(inboxId, async () => {
      const tasks = this.#waiting.get(inboxId) ?? [];
      this.#waiting.delete(inboxId);
      await this.#run(inboxId, tasks).finally(() => this.#engine.alive(inboxId));
    });
  }

  /** The inbox synced again: what was held for it goes out now. */
  release(inboxId: string): void {
    const held = this.#held.get(inboxId) ?? [];
    this.#held.delete(inboxId);
    for (const task of held) this.ask(task);
  }

  async #run(inboxId: string, tasks: WriteBackTask[]): Promise<void> {
    const ctx = this.#ctx;
    const inbox = await getInbox(ctx, inboxId);
    // A paused inbox is written nothing. Its actions still apply here and go out once it is resumed.
    const refused = inbox && !inbox.paused ? await this.#send(inboxId, tasks) : null;
    // Removed meanwhile: its records went with it, and a refusal (a Google sign-in is revoked at once) is nothing to tell.
    if (!await getInbox(ctx, inboxId)) {
      this.#held.delete(inboxId);
      return;
    }
    if (!refused) {
      this.#held.set(inboxId, [...(this.#held.get(inboxId) ?? []), ...tasks]);
      return;
    }
    // Only the actions that asked for what was refused are put back: the newest first, so each finds its thread as it
    // left it. One that was undone while it still waited asked for nothing, nor did its undo.
    const undone = new Set(tasks.flatMap(({ record, undo }) => (undo ? [record!.id] : [])));
    const neverAsked = new Set(tasks.flatMap(({ record, undo }) => (record && !undo && undone.has(record.id) ? [record.id] : [])));
    const failing = tasks.flatMap(({ record, threadIds, undo }) => {
      const asked = record && !neverAsked.has(record.id) && askedOf(record.kind);
      const error = asked && threadIds.map((id) => refused.get(id)?.[asked]).find(Boolean);
      return error ? [{ record: record!, asked, threadIds, undo, error }] : [];
    }).reverse();
    await inTurns(ctx, failing, async (part) => {
      for (const { record, undo, error } of part) {
        if (undo) await failUndo(ctx, record.id, undo, error);
        else await failRecord(ctx, record.id, error);
      }
    });
    // Put back at the provider whatever did go through. A refusal there is only logged.
    if (failing.length) this.ask({ inboxId, threadIds: unique(failing.flatMap(({ threadIds }) => threadIds)) });
    for (const { asked, threadIds } of failing) for (const id of threadIds) delete refused.get(id)?.[asked];
    const untold = [...refused.values()].flatMap((parts) => Object.values(parts));
    if (untold.length) ctx.host.log.error(`Couldn't update ${inboxId} at the provider (threads: ${untold.length}): ${untold[0]}`);
  }

  /**
   * Sends the provider what these tasks' threads still differ in, and stores what went through. Returns the threads it
   * refused a change to; null when the inbox is being closed and some was left unsent.
   */
  async #send(inboxId: string, tasks: readonly WriteBackTask[]): Promise<Map<string, Refused> | null> {
    const ctx = this.#ctx;
    const ids = tasks.some((task) => task.wholeInbox) ? await this.#threadsOf(inboxId) : unique(tasks.flatMap((task) => task.threadIds));
    const refused = new Map<string, Refused>();
    let sent = 0;
    for (const phase of ["trash", "place"] as const) {
      for await (const part of this.#changes(ids, phase)) {
        if (sent > 0 && this.#engine.closing(inboxId)) return null;
        sent += part.length;
        let results: ProviderOpResult[];
        try {
          results = await (await this.#engine.provider(inboxId)).apply(part.map(({ op }) => op));
        } catch (error) {
          results = part.map(() => ({ ok: false, error: errorMessage(error) }));
        }
        const recorded = await ctx.lock.run(async () => {
          const out = await recordResults(ctx, part, results);
          await this.#note(inboxId, tasks, out.notes);
          return out;
        });
        for (const [threadId, parts] of recorded.refused) refused.set(threadId, { ...parts, ...refused.get(threadId) });
        this.#engine.alive(inboxId);
      }
    }
    return refused;
  }

  /** What these threads differ in at the provider, in calls of `CHANGES_AT_ONCE`, a part of the threads read at a time. */
  async *#changes(threadIds: readonly string[], phase: Phase): AsyncGenerator<PlannedOp[]> {
    let waiting: PlannedOp[] = [];
    for (let at = 0; at < threadIds.length; at += THREADS_AT_ONCE) {
      // A turn of the event loop between two parts, as in `inTurns`.
      if (at > 0) await new Promise<void>((resolve) => setTimeout(resolve, 0));
      waiting = [...waiting, ...await this.#ctx.lock.run(() => planOps(this.#ctx, threadIds.slice(at, at + THREADS_AT_ONCE), phase))];
      while (waiting.length >= CHANGES_AT_ONCE) {
        yield waiting.slice(0, CHANGES_AT_ONCE);
        waiting = waiting.slice(CHANGES_AT_ONCE);
      }
    }
    if (waiting.length) yield waiting;
  }

  async #threadsOf(inboxId: string): Promise<string[]> {
    const rows = await this.#ctx.db.select({ id: threads.id }).from(threads).where(and(eq(threads.inboxId, inboxId), eq(threads.removed, false)));
    return rows.map(({ id }) => id);
  }

  /**
   * A provider's notes on changes that worked (all are about where a message is kept) go on the record that caused them:
   * the newest that moved or labelled the note's thread. A note on a tidy-up that no record caused is only logged.
   */
  async #note(inboxId: string, tasks: readonly WriteBackTask[], notes: ReadonlyArray<{ threadId: string; note: string }>): Promise<void> {
    if (notes.length === 0) return;
    const records = new Map(tasks.flatMap(({ record, threadIds }) =>
      (record && askedOf(record.kind) === "place" ? threadIds.map((id) => [id, record.id] as const) : [])));
    for (const { threadId, note } of notes) {
      const recordId = records.get(threadId);
      if (recordId) await noteRecord(this.#ctx, recordId, note);
      else this.#ctx.host.log.info(`Note from inbox ${inboxId}: ${note}`);
    }
  }
}
