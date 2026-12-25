// Asking the mailbox which addresses it sends from, and under which names (docs/contract-sending.md): after a good sync,
// now and then (sync/engine.ts).

import type { Address, MailProvider } from "@usualmail/core";
import { and, desc, eq, inArray, sql } from "drizzle-orm";
import { inboxes, messages, threads, type InboxRow } from "../db/index.ts";
import type { Ctx } from "../service/context.ts";
import { toInbox } from "../service/rows.ts";
import { getInbox } from "../service/store.ts";
import { errorMessage } from "../util.ts";
import { sendingOf } from "./names.ts";

/** How long what the mailbox said about its addresses is taken as it was. */
export const ADDRESSES_KEPT_MS = 6 * 60 * 60_000;
/** The longest name kept of what a mailbox says. */
const NAME_LIMIT = 200;

/** In how many threads, the newest first, a name is looked for: a whole inbox of 85,000 mails took five seconds to read. */
const THREADS_LOOKED_AT = 500;

/** The name on the newest mail the inbox sent from its own address of late, when one gives a name. */
async function newestSentName(ctx: Ctx, row: InboxRow): Promise<string | undefined> {
  const newest = ctx.db.select({ id: threads.id }).from(threads).where(eq(threads.inboxId, row.id)).orderBy(desc(threads.lastMessageAt)).limit(THREADS_LOOKED_AT);
  const found = await ctx.db.select({ from: messages.from }).from(messages).where(and(
    inArray(messages.threadId, newest),
    sql`lower(json_extract(${messages.from}, '$.email')) = ${row.address.toLowerCase()}`,
    eq(messages.outgoing, true),
    sql`json_extract(${messages.from}, '$.name') IS NOT NULL`,
  )).orderBy(desc(messages.date)).limit(1).get();
  return found?.from.name?.trim().slice(0, NAME_LIMIT) || undefined;
}

/**
 * Reads the addresses the mailbox sends from, with their names, and keeps them when they changed (`inbox.changed`): the
 * provider's own list where it has one (Gmail), else its own address; its own takes the name on its newest sent mail
 * when the provider gives none, or the one it had when none of the newest names it. A mailbox that won't say keeps what was known. Runs outside the lock.
 */
export async function readSendAddresses(ctx: Ctx, inboxId: string, provider: MailProvider): Promise<void> {
  const row = await getInbox(ctx, inboxId);
  if (!row) return;
  const own = row.address.toLowerCase();
  let list: Address[] = [{ email: own }];
  if (provider.sendAddresses) {
    try {
      list = (await provider.sendAddresses()).map(({ email, name }) => ({ email: email.toLowerCase(), ...(name?.trim() && { name: name.trim().slice(0, NAME_LIMIT) }) }));
    } catch (error) {
      ctx.host.log.info(`Couldn't read the addresses ${inboxId} sends from: ${errorMessage(error)}`);
      return;
    }
    if (!list.some((a) => a.email === own)) list.unshift({ email: own });
  }
  const mine = list.find((a) => a.email === own)!;
  if (!mine.name) {
    const name = await newestSentName(ctx, row) ?? row.mailboxAddresses?.find((a) => a.email === own)?.name;
    if (name) mine.name = name;
  }
  await ctx.lock.run(async () => {
    const current = await getInbox(ctx, inboxId);
    if (!current || JSON.stringify(current.mailboxAddresses) === JSON.stringify(list)) return;
    const next: InboxRow = { ...current, mailboxAddresses: list };
    // Known for the first time without saying anything new: kept quietly.
    const quiet = JSON.stringify(sendingOf(next)) === JSON.stringify(sendingOf(current));
    if (!quiet) next.version = current.version + 1;
    await ctx.db.update(inboxes).set({ mailboxAddresses: list, version: next.version }).where(eq(inboxes.id, inboxId));
    if (!quiet) ctx.emit({ type: "inbox.changed", inbox: toInbox(next) }, { countsUnchanged: true });
  });
}
