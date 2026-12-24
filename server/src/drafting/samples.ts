// How a person writes in an inbox (docs/contract-drafting.md, "How they write"): a few mails they sent from it, those to
// the person they are answering first, then the newest to others. Only that inbox's, and only what they wrote in them.

import { DRAFT_SAMPLE_LIMIT, DRAFT_SAMPLES_MAX, DRAFT_SAMPLES_TEXT_LIMIT, type Address } from "@usualmail/core";
import { sql } from "drizzle-orm";
import { ownWords } from "../answers/words.ts";
import type { InboxRow } from "../db/index.ts";
import { inList } from "../db/params.ts";
import { sendingOf } from "../sending/names.ts";
import type { Ctx } from "../service/context.ts";
import { blockedSenders } from "../service/store.ts";

/** One mail of the person's own. */
export interface DraftSample {
  words: string;
  /** Whom it went to first, in lower case: two mails to one person say no more about the writer than one. */
  to: string;
  /** Everybody it went to who has a name, for the check that none of them comes into an answer to somebody else. */
  names: string[];
}

/** How many threads are looked through, and how many of the samples may be to the person being answered. */
const THREADS_TO_THEM = 6;
const THREADS_TO_OTHERS = 24;
const TO_THEM_MAX = 4;
/** What is read of one mail before it is cleaned. */
const TEXT_READ = 6_000;
const HTML_READ = 30_000;
/** A mail with fewer words of its own ("Thanks!") says nothing about how they write. */
const SHORTEST = 30;

interface Row {
  thread_id: string;
  to_addresses: string;
  text: string | null;
  html: string | null;
}

export async function samplesOf(ctx: Ctx, inbox: InboxRow, threadId: string, answered: string | null): Promise<DraftSample[]> {
  const own = sendingOf(inbox).addresses.map((address) => address.email);
  const threadsBy = async (role: "from" | "to", emails: string[], limit: number) => (await ctx.db.all<{ id: string }>(sql`
    SELECT p.thread_id AS id FROM search_people AS p JOIN threads AS t ON t.id = p.thread_id
    WHERE p.inbox_id = ${inbox.id} AND p.role = ${role} AND ${inList(sql`p.email`, emails)}
      AND t.id <> ${threadId} AND t.trashed = 0 AND t.removed = 0
    GROUP BY p.thread_id ORDER BY max(p.last_at) DESC LIMIT ${limit}`)).map((row) => row.id);
  const toThem = answered ? await threadsBy("to", [answered], THREADS_TO_THEM) : [];
  const others = await threadsBy("from", own, THREADS_TO_OTHERS);
  const blocked = await blockedSenders(ctx, inbox.id);

  const samples: DraftSample[] = [];
  const seen = new Set<string>();
  let left = DRAFT_SAMPLES_TEXT_LIMIT;
  const take = async (ids: string[], most: number) => {
    if (!ids.length) return;
    const rows = await ctx.db.all<Row>(sql`
      SELECT thread_id, to_addresses, substr(text, 1, ${TEXT_READ}) AS text, substr(html, 1, ${HTML_READ}) AS html
      FROM messages WHERE ${inList(sql`thread_id`, ids)} AND outgoing = 1 AND automated = 0
      ORDER BY date DESC, id DESC LIMIT ${most * 4}`);
    let taken = 0;
    for (const row of rows) {
      if (taken >= most || samples.length >= DRAFT_SAMPLES_MAX || left < SHORTEST) return;
      const to = JSON.parse(row.to_addresses) as Address[];
      if (!to[0] || to.some((address) => blocked.has(address.email.toLowerCase()))) continue;
      const words = cutAtLine(ownWords(row.text, row.html), Math.min(DRAFT_SAMPLE_LIMIT, left));
      // The same mail sent to several people is read once.
      const same = words.slice(words.indexOf("\n") + 1, 200).toLowerCase();
      if (words.length < SHORTEST || seen.has(same)) continue;
      seen.add(same);
      left -= words.length;
      taken++;
      samples.push({ words, to: to[0].email.toLowerCase(), names: to.flatMap((address) => address.name?.trim() || []) });
    }
  };
  await take(toThem, TO_THEM_MAX);
  await take(others.filter((id) => !toThem.includes(id)), DRAFT_SAMPLES_MAX);
  return samples;
}

/** At most `limit` characters, cut where a line ends when one does in the second half, else at a word. */
function cutAtLine(text: string, limit: number): string {
  if (text.length <= limit) return text;
  const room = text.slice(0, limit);
  const line = room.lastIndexOf("\n");
  const at = line >= limit / 2 ? line : room.lastIndexOf(" ");
  return room.slice(0, at > 0 ? at : limit).trimEnd();
}
