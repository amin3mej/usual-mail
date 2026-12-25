// An inbox's receipts and invoices of some time (docs/contract-papers.md): which of its mails are one, what each says of
// the money, and its files. Worked out from the stored mail each time: no model is asked and nothing is fetched.

import {
  isPaperFile,
  PAYMENT_CATEGORIES,
  ServiceError,
  type AttachmentMeta,
  type Caller,
  type Paper,
  type PapersMissing,
  type PapersPage,
  type PapersQuery,
  type PaymentDetails,
} from "@usualmail/core";
import { and, asc, count, desc, eq, exists, gte, inArray, isNull, lt, ne, or, sql, type SQL } from "drizzle-orm";
import { servedPayment, writtenIn } from "../ai/payment.ts";
import { modelText } from "../ai/text.ts";
import { attachments, messages, threads, type MessageRow, type ThreadRow } from "../db/index.ts";
import { inList } from "../db/params.ts";
import { IMPORTED } from "../sync/ingest.ts";
import { decodeCursor, encodeCursor, iso, pageLimit, parseTime } from "../util.ts";
import { requireInbox, requirePerson } from "./access.ts";
import type { Ctx } from "./context.ts";
import { visible } from "./lists.ts";
import { toAttachment } from "./rows.ts";
import { check, PapersQuerySchema } from "./schemas.ts";
import { blockedSenders, shownIn } from "./store.ts";

/** From one moment on and before another. */
interface Span {
  from: number;
  to: number;
}

/** One of a thread's mails, with the files it brought. */
type Mail = Pick<MessageRow, "id" | "threadId" | "date" | "from" | "subject" | "outgoing"> & { files: AttachmentMeta[] };

export async function papers(ctx: Ctx, caller: Caller, input: PapersQuery): Promise<PapersPage> {
  requirePerson(caller, "list an inbox's receipts and invoices");
  const query = check(PapersQuerySchema, input, "Query");
  const inbox = await requireInbox(ctx, caller, query.inboxId);
  const span: Span = { from: parseTime(query.after, "after"), to: parseTime(query.before, "before") };
  if (span.from >= span.to) throw new ServiceError("invalid", "after must be earlier than before");
  const limit = pageLimit(query.limit);
  const past = query.cursor ? decodeCursor(query.cursor) : undefined;
  const rows = await ctx.db.select().from(threads).where(and(
    withMailIn(ctx, inbox.id, span),
    inArray(threads.category, [...PAYMENT_CATEGORIES]),
    eq(threads.screened, false),
    past && sql`(${threads.lastMessageAt} < ${past.at} OR (${threads.lastMessageAt} = ${past.at} AND ${threads.id} < ${String(past.tie)}))`,
  )).orderBy(desc(threads.lastMessageAt), desc(threads.id)).limit(limit + 1);
  const page = rows.slice(0, limit);
  const last = page.at(-1);
  const mails = await mailsOf(ctx, inbox.id, page);
  const items: Paper[] = [];
  for (const thread of page) items.push(...await papersOf(ctx, thread, mails.get(thread.id) ?? [], span));
  return {
    items,
    ...(rows.length > limit && last && { nextCursor: encodeCursor({ at: last.lastMessageAt, tie: last.id }) }),
    ...(!past && { missing: await missing(ctx, inbox.id, span) }),
  };
}

/** An inbox's threads, trashed ones and those gone from the mailbox left out, with mail sent to it in that time. */
function withMailIn(ctx: Ctx, inboxId: string, span: Span): SQL {
  const mail = ctx.db.select({ one: sql`1` }).from(messages).where(and(
    eq(messages.threadId, threads.id), gte(messages.date, span.from), lt(messages.date, span.to), eq(messages.outgoing, false),
  ));
  return and(eq(threads.inboxId, inboxId), visible(), gte(threads.lastMessageAt, span.from), exists(mail))!;
}

/** Each thread's mails as a person sees them, whenever they came, oldest first. */
async function mailsOf(ctx: Ctx, inboxId: string, rows: ThreadRow[]): Promise<Map<string, Mail[]>> {
  const blocked = await blockedSenders(ctx, inboxId);
  const shown = new Map(rows.map((row) => [row.id, shownIn(row.sender, blocked)]));
  const mails = (await ctx.db.select({
    id: messages.id, threadId: messages.threadId, date: messages.date, from: messages.from, subject: messages.subject, outgoing: messages.outgoing,
  }).from(messages).where(inList(messages.threadId, rows.map(({ id }) => id))).orderBy(asc(messages.date), asc(messages.id)))
    .filter((mail) => shown.get(mail.threadId)!(mail));
  const files = new Map<string, AttachmentMeta[]>();
  for (const row of await ctx.db.select().from(attachments).where(inList(attachments.messageId, mails.map(({ id }) => id))).orderBy(asc(attachments.position))) {
    const file = toAttachment(row);
    if (isPaperFile(file)) files.set(row.messageId, [...(files.get(row.messageId) ?? []), file]);
  }
  const byThread = new Map<string, Mail[]>();
  for (const mail of mails) byThread.set(mail.threadId, [...(byThread.get(mail.threadId) ?? []), { ...mail, files: files.get(mail.id) ?? [] }]);
  return byThread;
}

const NOTHING: PaymentDetails = { party: null, amount: null, refund: false, state: null, dueDate: null, what: null };

/**
 * A thread's papers of that time: each mail that brought a file, and the newest that says the thread's amount when none of
 * those does. A thread with neither a file nor an amount to go by, or wholly of that time, has its newest mail at least.
 */
async function papersOf(ctx: Ctx, thread: ThreadRow, mails: Mail[], span: Span): Promise<Paper[]> {
  const sent = mails.filter(({ outgoing }) => !outgoing);
  const inside = sent.filter(({ date }) => date >= span.from && date < span.to);
  const newest = sent.at(-1);
  if (!inside.length || !newest) return [];
  const payment = servedPayment(thread.payment);
  const amount = payment?.amount;
  // Alone, a mail is what the amount was read in.
  const says = !amount ? [] : mails.length === 1 ? sent : await saying(ctx, sent.filter(({ date }) => date >= span.from), amount);
  const withFiles = sent.filter(({ files }) => files.length);

  const chosen = new Set(inside.filter((mail) => withFiles.includes(mail)));
  const saysInside = says.filter((mail) => inside.includes(mail));
  if (saysInside.length && !saysInside.some((mail) => chosen.has(mail))) chosen.add(saysInside.at(-1)!);
  const whole = inside.length === sent.length;
  if (!chosen.size && (whole || (!amount && !withFiles.length))) chosen.add(newest);

  // The thread's details are its newest facts: about the last mail that says the amount, or without one the last file's.
  // A reminder after the invoice, in the same time, is about the invoice.
  const last = amount ? says.at(-1) : (withFiles.at(-1) ?? newest);
  const about = last && saysInside.includes(last) ? saysInside.findLast((mail) => chosen.has(mail)) : last;
  const detailsOf = (mail: Mail, known: PaymentDetails): PaymentDetails => {
    if (mail === about) return known;
    // An earlier mail with the same amount: whether it is still due, or was the one paid back, isn't known of it.
    return { ...NOTHING, party: known.party, amount: says.includes(mail) && !known.refund ? known.amount : null };
  };
  return inside.filter((mail) => chosen.has(mail)).map((mail) => ({
    messageId: mail.id,
    threadId: thread.id,
    inboxId: thread.inboxId,
    date: iso(mail.date),
    from: mail.from,
    subject: mail.subject,
    category: thread.category as Paper["category"],
    ...(payment && { payment: detailsOf(mail, payment) }),
    files: mail.files,
  }));
}

/** Those that say the amount, looked for as the AI's answer was checked (`writtenIn`). One at a time: a mail may be large. */
async function saying(ctx: Ctx, mails: Mail[], { minor, currency }: NonNullable<PaymentDetails["amount"]>): Promise<Mail[]> {
  const found: Mail[] = [];
  for (const mail of mails) {
    const [body] = await ctx.db.select({ text: messages.text, html: messages.html }).from(messages).where(eq(messages.id, mail.id));
    const text = body ? modelText(body.text, body.html) : "";
    if (writtenIn(minor, currency, `${mail.subject}\n${text}`)) found.push(mail);
  }
  return found;
}

async function missing(ctx: Ctx, inboxId: string, span: Span): Promise<PapersMissing> {
  const rows = await ctx.db.select({ screened: threads.screened, threads: count() }).from(threads).where(and(
    withMailIn(ctx, inboxId, span),
    or(
      and(eq(threads.screened, true), inArray(threads.category, [...PAYMENT_CATEGORIES])),
      and(eq(threads.screened, false), eq(threads.category, "unknown")),
    ),
  )).groupBy(threads.screened);
  const counted = (screened: boolean) => rows.find((row) => row.screened === screened)?.threads ?? 0;
  return { screened: counted(true), unsorted: counted(false), heldSince: await heldSince(ctx, inboxId) };
}

/** How many of an inbox's oldest threads are looked at together. */
const OLDEST = 20;

/** When the oldest mail the server took from the mailbox is from; what a search of the mailbox brought in doesn't say. */
async function heldSince(ctx: Ctx, inboxId: string): Promise<string | null> {
  for (let offset = 0; ; offset += OLDEST) {
    const oldest = await ctx.db.select({ id: threads.id, at: threads.lastMessageAt }).from(threads)
      .where(eq(threads.inboxId, inboxId)).orderBy(asc(threads.lastMessageAt), asc(threads.id)).limit(OLDEST).offset(offset);
    if (!oldest.length) return null;
    const synced = await ctx.db.select({ id: messages.threadId, at: sql<number>`min(${messages.date})` }).from(messages)
      .where(and(inList(messages.threadId, oldest.map(({ id }) => id)), or(isNull(messages.listed), ne(messages.listed, IMPORTED))))
      .groupBy(messages.threadId);
    if (synced.length) return iso(Math.min(...synced.map(({ at }) => at)));
  }
}
