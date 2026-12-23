// Alerts from new mail to a device (docs/contract-alerts.md): the messages waiting to be decided, what is raised, and what
// an app that was cut off is told. The sync engine's timer calls `fire` for those whose wait is over.

import { ALERT_MAX_AGE_MS, ALERT_WAITS_MS, ALERTS_LISTED_MAX, type AlertKind, type AlertsQuery, type Caller, type MailAlert } from "@usualmail/core";
import { and, asc, desc, eq, gt, isNotNull, isNull, lt, lte, type SQL } from "drizzle-orm";
import { alerts, type AlertRow } from "../db/index.ts";
import { inList } from "../db/params.ts";
import { requirePerson } from "../service/access.ts";
import type { AlertQueue, Ctx } from "../service/context.ts";
import { AlertsQuerySchema, check } from "../service/schemas.ts";
import { getThread } from "../service/store.ts";
import { errorMessage, parseTime } from "../util.ts";
import { alertMail } from "./mail.ts";
import { decide } from "./decide.ts";
import type { Pushes } from "./push.ts";
import { compose } from "./words.ts";

/** How long a raised alert's row is kept. */
const KEPT_MS = 24 * 60 * 60_000;

export class Alerts implements AlertQueue {
  readonly #ctx: Ctx;
  readonly #pushes: Pushes;
  readonly #track: (work: Promise<unknown>) => void;

  constructor(ctx: Ctx, pushes: Pushes, track: (work: Promise<unknown>) => void) {
    this.#ctx = ctx;
    this.#pushes = pushes;
    this.#track = track;
  }

  settle(threadIds: readonly string[]): void {
    if (threadIds.length) this.#settle(inList(alerts.threadId, threadIds));
  }

  settleAll(): void {
    this.#settle(undefined);
  }

  fire(): void {
    this.#settle(lte(alerts.dueBy, this.#ctx.now()));
  }

  cameBack(rows: ReadonlyArray<{ id: string; inboxId: string }>): void {
    for (const { id, inboxId } of rows) this.#raise({ kind: "come_back", inboxId, threadId: id, draftId: null });
  }

  sendFailed(draft: { id: string; inboxId: string; threadId: string | null }): void {
    this.#raise({ kind: "send_failed", inboxId: draft.inboxId, threadId: draft.threadId, draftId: draft.id });
  }

  /** Decides the waiting messages chosen, and raises what they come to. */
  #settle(which: SQL | undefined): void {
    this.#run(async () => {
      const ctx = this.#ctx;
      const waiting = await ctx.db.select().from(alerts).where(and(isNotNull(alerts.dueBy), which)).orderBy(asc(alerts.at), asc(alerts.id));
      const raised: MailAlert[] = [];
      for (const row of waiting) {
        const kind = await decide(ctx, row);
        if (kind === "wait") {
          // Asked again once the gate has judged it, or when this wait is over too.
          if (row.dueBy! <= ctx.now()) await ctx.db.update(alerts).set({ dueBy: ctx.now() + ALERT_WAITS_MS }).where(eq(alerts.id, row.id));
          continue;
        }
        const alert = kind && await this.#keep({ ...row, kind });
        if (alert) raised.push(alert);
        else await ctx.db.delete(alerts).where(eq(alerts.id, row.id));
      }
      if (waiting.length) ctx.hooks.timersChanged();
      return raised;
    });
  }

  #raise(about: { kind: AlertKind; inboxId: string; threadId: string | null; draftId: string | null }): void {
    this.#run(async () => {
      const alert = await this.#keep({ id: this.#ctx.id("alr"), messageId: null, at: 0, dueBy: null, ...about });
      return alert ? [alert] : [];
    });
  }

  /** Stores the row as raised now, and answers with its words; nothing is kept when there is nothing left to say. */
  async #keep(row: AlertRow): Promise<MailAlert | null> {
    const ctx = this.#ctx;
    const raised: AlertRow = { ...row, at: ctx.now(), dueBy: null };
    const alert = await compose(ctx, raised);
    if (!alert) return null;
    await ctx.db.delete(alerts).where(lt(alerts.at, ctx.now() - KEPT_MS));
    await ctx.db.insert(alerts).values(raised)
      .onConflictDoUpdate({ target: alerts.id, set: { kind: raised.kind, at: raised.at, dueBy: null } });
    return alert;
  }

  /** Under the lock, then tells every device. An alert that can't be made is no reason for the mail to fail. */
  #run(work: () => Promise<MailAlert[]>): void {
    this.#track(this.#ctx.lock.run(work).then(async (raised) => {
      for (const alert of raised) this.#ctx.emit({ type: "alert.raised", alert }, { countsUnchanged: true });
      for (const alert of raised) await this.#pushes.alert(alert);
    }).catch((error: unknown) => this.#ctx.host.log.error(`Couldn't raise an alert: ${errorMessage(error)}`)));
  }
}

/** When the next waiting message is decided whatever the AI does, if any waits. */
export async function nextAlertDue(ctx: Ctx): Promise<number | null> {
  const row = await ctx.db.select({ at: alerts.dueBy }).from(alerts).where(isNotNull(alerts.dueBy)).orderBy(asc(alerts.dueBy)).limit(1).get();
  return row?.at ?? null;
}

/** The last hour's alerts that still tell of something, oldest first. */
export async function recentAlerts(ctx: Ctx, caller: Caller, input: AlertsQuery): Promise<MailAlert[]> {
  requirePerson(caller, "see alerts");
  const { since } = check(AlertsQuerySchema, input, "Query");
  const after = Math.max(ctx.now() - ALERT_MAX_AGE_MS, since === undefined ? 0 : parseTime(since, "since"));
  const rows = await ctx.db.select().from(alerts).where(and(isNull(alerts.dueBy), gt(alerts.at, after)))
    .orderBy(desc(alerts.at), desc(alerts.id)).limit(ALERTS_LISTED_MAX);
  const out: MailAlert[] = [];
  for (const row of rows.reverse()) {
    if (!await stillTells(ctx, row)) continue;
    const alert = await compose(ctx, row);
    if (alert) out.push(alert);
  }
  return out;
}

/** False once its mail was read, or its thread done or trashed. */
async function stillTells(ctx: Ctx, row: AlertRow): Promise<boolean> {
  if (row.kind === "send_failed") return true;
  const thread = row.threadId ? await getThread(ctx, row.threadId) : undefined;
  if (!thread || thread.trashed || thread.removed) return false;
  if (row.kind === "come_back") return !thread.done;
  const mail = await alertMail(ctx, row);
  return mail !== null && mail.message.unread && (!thread.done || row.kind === "code" || row.kind === "sender");
}
