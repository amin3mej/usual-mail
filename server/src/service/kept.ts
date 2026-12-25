// What no agent sees (docs/contract-agents.md, "Kept from agents"): a thread whose mail can let whoever reads it into an
// account, by its category, by why it skipped Screening, or by what fixed rules found in it (codes/lets-in.ts). The same
// condition twice: in SQL for lists, counts and searches, and on a row for one thread.

import type { ScreeningPass } from "@usualmail/core";
import { sql, type SQL } from "drizzle-orm";
import { LETS_IN, letsIn, type LetsIn, type ShownMail } from "../codes/lets-in.ts";
import { threads, type ThreadRow } from "../db/index.ts";

/** The kinds of mail that skip Screening which are a way in themselves. */
const WAYS_IN: readonly ScreeningPass[] = ["code", "sign_in", "email_confirmation", "account"];
/**
 * Who settles what mail is, when it only may be a way in: the server's AI, which read it, a person, and an agent, which
 * only ever files what it was let see, or it would lose sight of the mail by filing it.
 */
const SETTLES: readonly string[] = ["ai", "person", "agent"];
/** And a rule or the mailbox, by filing it as one of these: an order's number looks like a code, and isn't one. */
const FILES: readonly string[] = ["rule", "mailbox"];
const HARMLESS: readonly string[] = ["invoice", "receipt"];

/** The parts of a thread that say whether agents may see it. */
export type KeptParts = Pick<ThreadRow, "category" | "categorizedBy" | "skippedScreening" | "letsIn">;

/** Whether somebody has decided what the thread is, so what its mail only may hold counts no more. */
function isSettled(row: Pick<KeptParts, "category" | "categorizedBy">): boolean {
  const by = row.categorizedBy ?? "";
  return SETTLES.includes(by) || (FILES.includes(by) && HARMLESS.includes(row.category));
}

export function isKept(row: KeptParts): boolean {
  return row.category === "otp"
    || (row.skippedScreening !== null && WAYS_IN.includes(row.skippedScreening))
    || row.letsIn === LETS_IN.says
    || (row.letsIn === LETS_IN.may && !isSettled(row));
}

const anyOf = (values: readonly string[]): SQL => sql.raw(values.map((value) => `'${value}'`).join(", "));

/** `isKept` in SQL, over `threads`. Never null, so it can be turned round. */
export function keptWhere(): SQL {
  const by = sql`coalesce(${threads.categorizedBy}, '')`;
  return sql`(${threads.category} = 'otp' OR coalesce(${threads.skippedScreening}, '') IN (${anyOf(WAYS_IN)})
    OR ${threads.letsIn} = ${sql.raw(String(LETS_IN.says))} OR (${threads.letsIn} = ${sql.raw(String(LETS_IN.may))}
      AND NOT (${by} IN (${anyOf(SETTLES)}) OR (${by} IN (${anyOf(FILES)}) AND ${threads.category} IN (${anyOf(HARMLESS)})))))`;
}

/** The threads an agent may see, as far as their mail goes: every list, count and search an agent asks for has it. */
export const agentsMaySee = (): SQL => sql`NOT ${keptWhere()}`;

/**
 * What a message that joins `thread` shows, as it is stored (`messages.letsIn`). What it only may hold counts until
 * somebody decides what the thread is; a decision made before it came was about other mail, so in a thread that had
 * shown nothing of the kind it counts for good.
 */
export function markOf(thread: KeptParts, mail: ShownMail): LetsIn {
  const found = letsIn(mail);
  return found === LETS_IN.may && thread.letsIn === LETS_IN.nothing && isSettled(thread) ? LETS_IN.says : found;
}
