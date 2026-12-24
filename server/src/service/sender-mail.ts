// One sender's mail as a whole (docs/contract-senders.md): how much it is, its threads listed, and one action for all of
// it. A sender's mail is the threads they began (`threads.sender`) in one inbox, trashed ones and those gone from the
// mailbox left out. It is counted from the stored mail each time, and all of it is a person's.

import type { ActionInput, Actor, Caller, Page, SenderActInput, SenderActResult, SenderMail, SenderRef, SenderStanding, SenderThreadsQuery, Thread } from "@usualmail/core";
import { and, count, desc, eq, isNotNull, max, min, sql, type SQL } from "drizzle-orm";
import { messages, threads } from "../db/index.ts";
import { unsubscribesOf } from "../unsubscribe/requests.ts";
import { iso } from "../util.ts";
import { requireInbox, requirePerson } from "./access.ts";
import { performAll } from "./actions.ts";
import type { Ctx } from "./context.ts";
import { visible } from "./lists.ts";
import { check, SenderActSchema, SenderRefSchema, SenderThreadsQuerySchema } from "./schemas.ts";
import { senderAddress } from "./senders.ts";
import { getInbox, getThreads, senderStatus } from "./store.ts";
import { inTurns } from "./turns.ts";
import { threadPage } from "./views.ts";

export async function senderMail(ctx: Ctx, caller: Caller, input: SenderRef): Promise<SenderMail> {
  requirePerson(caller, "see all of a sender's mail");
  const { inboxId, address } = check(SenderRefSchema, input, "Sender");
  const inbox = await requireInbox(ctx, caller, inboxId);
  return mailOf(ctx, inbox.id, senderAddress(address));
}

export async function senderThreads(ctx: Ctx, caller: Caller, input: SenderThreadsQuery): Promise<Page<Thread>> {
  requirePerson(caller, "see all of a sender's mail");
  const { inboxId, address, ...query } = check(SenderThreadsQuerySchema, input, "Query");
  const inbox = await requireInbox(ctx, caller, inboxId);
  return threadPage(ctx, caller, [inbox.id], eq(threads.sender, senderAddress(address)), query);
}

/** Only the threads there are when it starts, and only those the action would change; it goes on if the caller is gone. */
export async function actOnSender(ctx: Ctx, caller: Caller, input: SenderActInput): Promise<SenderActResult> {
  requirePerson(caller, "act on all of a sender's mail");
  const { inboxId, address: written, action } = check(SenderActSchema, input, "Action");
  const address = senderAddress(written);
  const inbox = await requireInbox(ctx, caller, inboxId);
  const rows = await ctx.db.select({ id: threads.id }).from(threads)
    .where(and(theirs(inbox.id, address), wouldChange[action.kind]))
    .orderBy(desc(threads.lastMessageAt), desc(threads.id));
  const batch = ctx.id("bat");
  const work = actOnAll(ctx, inbox.id, rows.map(({ id }) => id), { action, actor: caller.actor, batch });
  ctx.background(work);
  const changed = await work;
  return { ...(changed && { batch }), changed, sender: await mailOf(ctx, inbox.id, address) };
}

async function actOnAll(ctx: Ctx, inboxId: string, ids: string[], deed: { action: ActionInput; actor: Actor; batch: string }): Promise<number> {
  let changed = 0;
  await inTurns(ctx, ids, async (part) => {
    // As they are now: the inbox may have been removed since, or a thread trashed.
    const inbox = await getInbox(ctx, inboxId);
    if (!inbox) return;
    const rows = await getThreads(ctx, part);
    const targets = part.flatMap((id) => rows.get(id) ?? []).filter((thread) => !thread.trashed && !thread.removed);
    const records = await performAll(ctx, deed, targets.map((thread) => ({ inbox, thread })));
    changed += records.filter((record) => record !== null).length;
  });
  return changed;
}

const wouldChange: Record<SenderActInput["action"]["kind"], SQL | undefined> = {
  done: eq(threads.done, false),
  read: eq(threads.unread, true),
  trash: undefined,
};

function theirs(inboxId: string, address: string): SQL {
  return and(eq(threads.inboxId, inboxId), eq(threads.sender, address), visible())!;
}

const STANDING = { known: "let_in", blocked: "blocked" } as const satisfies Record<string, SenderStanding>;

async function mailOf(ctx: Ctx, inboxId: string, address: string): Promise<SenderMail> {
  const where = theirs(inboxId, address);
  const counts = (await ctx.db.select({
    threads: count(),
    open: sql<number>`coalesce(sum(NOT ${threads.done}), 0)`,
    unread: sql<number>`coalesce(sum(${threads.unread}), 0)`,
  }).from(threads).where(where).get())!;
  const wrote = and(where, eq(sql`lower(json_extract(${messages.from}, '$.email'))`, address));
  const mail = (await ctx.db.select({ messages: count(), first: min(messages.date), last: max(messages.date) })
    .from(messages).innerJoin(threads, eq(threads.id, messages.threadId)).where(wrote).get())!;
  const name = sql<string | null>`trim(json_extract(${messages.from}, '$.name'))`;
  const named = await ctx.db.select({ name }).from(messages).innerJoin(threads, eq(threads.id, messages.threadId))
    .where(and(wrote, sql`${name} <> ''`)).orderBy(desc(messages.date), desc(messages.id)).limit(1).get();
  const pictured = await ctx.db.select({ avatar: threads.avatar }).from(threads)
    .where(and(where, isNotNull(threads.avatar))).orderBy(desc(threads.lastMessageAt), desc(threads.id)).limit(1).get();
  const status = await senderStatus(ctx, inboxId, address);
  const unsubscribe = (await unsubscribesOf(ctx, inboxId, [address])).get(address);
  return {
    inboxId,
    address,
    ...(named?.name && { name: named.name }),
    ...(pictured?.avatar && { avatar: pictured.avatar }),
    standing: status ? STANDING[status] : "new",
    ...counts,
    messages: mail.messages,
    firstAt: mail.first === null ? null : iso(mail.first),
    lastAt: mail.last === null ? null : iso(mail.last),
    ...(unsubscribe && { unsubscribe }),
  };
}
