// Which new mail raises an alert, and what kind (docs/contract-alerts.md, "What raises one"). `mailArrived` notes a message
// as it is stored; `decide` answers for it once it is sorted, or once nobody will sort it in time.

import { ALERT_MAX_AGE_MS, ALERT_WAITS_MS, withinAlertHours, type AlertKind } from "@usualmail/core";
import { and, eq, isNotNull, ne } from "drizzle-orm";
import { findCode } from "../codes/find.ts";
import { alerts, threads, type AlertRow, type InboxRow, type ThreadRow } from "../db/index.ts";
import type { Ctx } from "../service/context.ts";
import { blockedSenders } from "../service/store.ts";
import { alertMail, signInLink, type AlertMail } from "./mail.ts";
import { alertsOf, chosenFor } from "./settings.ts";

const DAY_MS = 24 * 60 * 60_000;

/** A new message someone else sent, as the sync stored it. */
export interface Arrived {
  inbox: InboxRow;
  threadId: string;
  messageId: string;
  from: string;
  /** Its own time. */
  date: number;
}

/**
 * Notes new mail that may raise an alert, in place of an older one of its thread that is still waiting. Answers whether
 * it did. Under the lock.
 */
export async function mailArrived(ctx: Ctx, mail: Arrived, own: () => Promise<Set<string>>): Promise<boolean> {
  if (!stillNews(ctx, mail) || (await own()).has(mail.from.toLowerCase())) return false;
  const now = ctx.now();
  await ctx.db.delete(alerts).where(and(eq(alerts.threadId, mail.threadId), isNotNull(alerts.dueBy)));
  await ctx.db.insert(alerts).values({
    id: ctx.id("alr"), inboxId: mail.inbox.id, threadId: mail.threadId, messageId: mail.messageId, draftId: null, kind: null,
    at: now, dueBy: now + ALERT_WAITS_MS,
  });
  return true;
}

/**
 * An hour old at most. Up to a day when the mailbox was last read within the hour: then it came since, held up on its
 * way or dated by a clock that is off.
 */
function stillNews(ctx: Ctx, { inbox, date }: Arrived): boolean {
  const age = ctx.now() - date;
  if (age <= ALERT_MAX_AGE_MS) return true;
  return age <= DAY_MS && inbox.lastSyncedAt !== null && ctx.now() - inbox.lastSyncedAt <= ALERT_MAX_AGE_MS;
}

/** What a waiting message raises: a kind, nothing (null), or `wait` while the screening gate still judges it. */
export async function decide(ctx: Ctx, row: AlertRow): Promise<AlertKind | "wait" | null> {
  // Left over from before a stop, too long ago to be news.
  if (ctx.now() - row.at > ALERT_MAX_AGE_MS) return null;
  const mail = await alertMail(ctx, row);
  if (!mail || mail.inbox.paused || !mail.message.unread) return null;
  const { message, thread, inbox } = mail;
  if (thread.trashed || thread.removed || waitsToComeBack(ctx, thread)) return null;
  const sender = message.from.email.toLowerCase();
  if ((await blockedSenders(ctx, inbox.id)).has(sender)) return null;
  const chosen = await chosenFor(ctx, inbox.id, sender);
  if (chosen === "never") return null;
  // Whatever it is, and also when a rule files their mail away as done.
  if (chosen === "always") return "sender";
  if (thread.gatePending) return "wait";
  const wanted = alertsOf(inbox);
  if (holdsCode(ctx, mail)) return wanted.codes && !thread.screened ? "code" : null;
  if (thread.done || !withinAlertHours(wanted.hours, new Date(ctx.now()))) return null;
  if (thread.screened) return wanted.newSenders && await firstMail(ctx, thread) ? "new_sender" : null;
  return wanted.people && fromPerson(mail) ? "person" : null;
}

function waitsToComeBack(ctx: Ctx, thread: ThreadRow): boolean {
  return thread.comeBackAt !== null && thread.comeBackAt > ctx.now();
}

/** Mail in `otp`, or machine-sent mail nobody has sorted, that holds a code or, in `otp`, a sign-in link. */
function holdsCode(ctx: Ctx, mail: AlertMail): boolean {
  const { message, thread } = mail;
  const unsorted = thread.category === "unknown" && message.automated;
  if (thread.category !== "otp" && !unsorted) return false;
  if (findCode(message.subject, message.text, message.html) !== null) return true;
  return !unsorted && signInLink(ctx, mail) !== null;
}

/** A person wrote it: a conversation, or while nobody has sorted it, mail that doesn't look machine-sent or like a list's. */
function fromPerson({ message, thread }: AlertMail): boolean {
  return thread.category === "conversation" || (thread.category === "unknown" && !message.automated && !message.listId);
}

/** Nothing else of theirs is here. */
async function firstMail(ctx: Ctx, thread: ThreadRow): Promise<boolean> {
  if (thread.messageCount > 1 || !thread.sender) return false;
  const other = await ctx.db.select({ id: threads.id }).from(threads)
    .where(and(eq(threads.inboxId, thread.inboxId), eq(threads.sender, thread.sender), ne(threads.id, thread.id))).limit(1).get();
  return other === undefined;
}
