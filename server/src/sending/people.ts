// Whom a mail may be written to (docs/contract-sending.md, "Who to write to"): people from the mail the server holds, by
// the start of a word of their name or their address, for suggestions while a person types.

import { type Caller, type PeopleQuery, type Person } from "@usualmail/core";
import { sql } from "drizzle-orm";
import { contains } from "../db/match.ts";
import { inList } from "../db/params.ts";
import { fold } from "../search/terms.ts";
import { requireInbox, requirePerson, visibleInboxIds } from "../service/access.ts";
import type { Ctx } from "../service/context.ts";
import { check, PeopleQuerySchema } from "../service/schemas.ts";
import { iso } from "../util.ts";

/** Addresses nobody reads: never suggested, and nobody's answer is waited for there (answers/owed.ts). */
export const UNANSWERED = /^(?:no-?reply|do-?not-?reply|donotreply|noreply|mailer-daemon|postmaster|bounces?|notifications?|notify|newsletter|unsubscribe)(?:[+._-].*)?@/i;

/**
 * People whose name or address has each typed word as a word start: those an inbox has written to first, the newest
 * first; then those who wrote to it. With an inbox named, its people come before the other inboxes' (one bookkeeper
 * may work for two companies). Nobody blocked, there or where the mail is, or still in Screening, and only from mail
 * between people (a shop's receipts name no one to write to), unless the inbox wrote to them.
 */
export async function people(ctx: Ctx, caller: Caller, input: PeopleQuery): Promise<Person[]> {
  requirePerson(caller, "look up whom to write to");
  const query = check(PeopleQuerySchema, input, "Query");
  const home = query.inboxId === undefined ? undefined : (await requireInbox(ctx, caller, query.inboxId)).id;
  const scope = await visibleInboxIds(ctx, caller);
  if (!scope.length) return [];
  const limit = query.limit ?? 8;
  const words = fold(query.q ?? "").trim().split(" ").filter(Boolean).slice(0, 6);
  const wrote = sql`EXISTS (SELECT 1 FROM messages AS m WHERE m.thread_id = p.thread_id AND m.outgoing = 1)`;
  const like = words.map((word) => contains(sql`p.folded`, ` ${word}`));
  const near = home === undefined ? wrote : sql`(p.inbox_id = ${home}) * 2 + ${wrote}`;
  const blockedIn = home === undefined ? sql`s.inbox_id = p.inbox_id` : sql`s.inbox_id IN (p.inbox_id, ${home})`;
  const rows = await ctx.db.all<{ email: string; last: number }>(sql`
    SELECT p.email AS email, max(p.last_at) AS last, max(${near}) AS near
    FROM search_people AS p JOIN threads AS t ON t.id = p.thread_id
    WHERE ${inList(sql`p.inbox_id`, scope)} AND t.trashed = 0 AND t.removed = 0 AND t.screened = 0
      AND (t.category IN ('conversation', 'unknown') OR ${wrote})
      AND p.email NOT IN (SELECT lower(address) FROM inboxes)
      AND NOT EXISTS (SELECT 1 FROM senders AS s WHERE ${blockedIn} AND s.email = p.email AND s.status = 'blocked')
      ${words.length ? sql`AND ${sql.join(like, sql` AND `)}` : sql``}
    GROUP BY p.email ORDER BY near DESC, last DESC, p.email ASC LIMIT ${limit * 3 + 10}`);
  const found = rows.filter((row) => !UNANSWERED.test(row.email)).slice(0, limit);
  if (!found.length) return [];
  const names = await ctx.db.all<{ email: string; name: string }>(sql`
    SELECT email, name FROM search_people AS p
    WHERE p.name IS NOT NULL AND ${inList(sql`p.inbox_id`, scope)} AND ${inList(sql`p.email`, found.map((row) => row.email))}
    ORDER BY p.last_at DESC`);
  return found.map((row) => {
    const name = names.find((n) => n.email === row.email)?.name;
    return { email: row.email, ...(name && { name }), lastAt: iso(Number(row.last)) };
  });
}
