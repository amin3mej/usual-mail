// Each inbox's choice of what raises an alert (docs/contract-alerts.md, "Each inbox's choice"), and the senders a person
// chose "always" or "never" for.

import {
  ALERT_SENDERS_MAX, DEFAULT_INBOX_ALERTS, ServiceError,
  type AlertSender, type AlertSenderInput, type Caller, type InboxAlerts, type InboxAlertsPatch, type SenderAlerts,
} from "@usualmail/core";
import { and, asc, count, desc, eq } from "drizzle-orm";
import { alertSenders, threads, type InboxRow } from "../db/index.ts";
import { requireInbox, requirePerson } from "../service/access.ts";
import type { Ctx } from "../service/context.ts";
import { AlertSenderSchema, check } from "../service/schemas.ts";

export function alertsOf(row: Pick<InboxRow, "alerts">): InboxAlerts {
  return { ...DEFAULT_INBOX_ALERTS, ...row.alerts };
}

/** What a change leaves, its days in order and once each. */
export function changedAlerts(row: Pick<InboxRow, "alerts">, patch: InboxAlertsPatch): InboxAlerts {
  const current = alertsOf(row);
  const hours = patch.hours === undefined ? current.hours : patch.hours;
  return {
    people: patch.people ?? current.people,
    codes: patch.codes ?? current.codes,
    newSenders: patch.newSenders ?? current.newSenders,
    hours: hours && { ...hours, days: [...new Set(hours.days)].sort((a, b) => a - b) },
  };
}

/** What the person chose for this sender, or null: then the inbox decides. */
export async function chosenFor(ctx: Ctx, inboxId: string, address: string): Promise<SenderAlerts | null> {
  const row = await ctx.db.select({ alerts: alertSenders.alerts }).from(alertSenders)
    .where(and(eq(alertSenders.inboxId, inboxId), eq(alertSenders.address, address))).get();
  return row?.alerts ?? null;
}

export async function listAlertSenders(ctx: Ctx, caller: Caller): Promise<AlertSender[]> {
  requirePerson(caller, "see which senders alert");
  const rows = await ctx.db.select().from(alertSenders).orderBy(asc(alertSenders.inboxId), asc(alertSenders.address));
  return Promise.all(rows.map((row) => named(ctx, row)));
}

/** Under the lock. */
export async function setAlertSender(ctx: Ctx, caller: Caller, input: AlertSenderInput): Promise<AlertSender | null> {
  requirePerson(caller, "choose which senders alert");
  const { inboxId, alerts, ...data } = check(AlertSenderSchema, input, "Sender");
  await requireInbox(ctx, caller, inboxId);
  const address = data.address.trim().toLowerCase();
  const current = await chosenFor(ctx, inboxId, address);
  if (alerts === "default") {
    if (!current) return null;
    await ctx.db.delete(alertSenders).where(and(eq(alertSenders.inboxId, inboxId), eq(alertSenders.address, address)));
    ctx.emit({ type: "alert.sender.changed", inboxId, address }, { countsUnchanged: true });
    return null;
  }
  const sender = await named(ctx, { inboxId, address, alerts });
  if (current === alerts) return sender;
  if (!current) {
    const kept = await ctx.db.select({ n: count() }).from(alertSenders).where(eq(alertSenders.inboxId, inboxId)).get();
    if ((kept?.n ?? 0) >= ALERT_SENDERS_MAX) {
      throw new ServiceError("invalid", `An inbox can have a choice of its own for at most ${ALERT_SENDERS_MAX} senders`);
    }
  }
  await ctx.db.insert(alertSenders).values({ inboxId, address, alerts })
    .onConflictDoUpdate({ target: [alertSenders.inboxId, alertSenders.address], set: { alerts } });
  ctx.emit({ type: "alert.sender.changed", inboxId, address, sender }, { countsUnchanged: true });
  return sender;
}

/** With the name on the newest thread they started here, if it has one. */
async function named(ctx: Ctx, row: { inboxId: string; address: string; alerts: SenderAlerts }): Promise<AlertSender> {
  const newest = await ctx.db.select({ participants: threads.participants }).from(threads)
    .where(and(eq(threads.inboxId, row.inboxId), eq(threads.sender, row.address))).orderBy(desc(threads.lastMessageAt)).limit(1).get();
  const name = newest?.participants.find((person) => person.email.toLowerCase() === row.address)?.name?.trim();
  return { ...row, ...(name && { name }) };
}
