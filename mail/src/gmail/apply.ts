/**
 * Writing Usual Mail's changes back to Gmail with labels: INBOX for "in the inbox", one label per filed category,
 * one for Screening, one per stack, one for a snooze and one for an open task under "Usual Mail/", UNREAD for seen, and
 * Gmail's own trash.
 * Gmail keeps every label on a message, so a screened message carries its category's label too, and a message in the
 * inbox carries any of them: the server's sorting only labels there (docs/contract-sync.md, "Providers"). Refs never
 * change in Gmail.
 *
 * Messages that need the same labels changed go in one `messages.batchModify` once that costs less of Gmail's quota than
 * asking for each: archiving 4,000 mails is four requests and 200 units in place of 4,000 and 20,000.
 */
import { FILED_CATEGORIES, STACKS, type ProviderOp, type ProviderOpResult } from "@usualmail/core";
import { failsTheBatch, GmailApiError, type GmailClient } from "./client.ts";
import { groupsBy, stretches, type Asked } from "../groups.ts";
import type { LabelBook } from "./labels.ts";
import { COST } from "./limits.ts";

/** Said on a write whose Snoozed label Gmail refused to make; the snooze holds in Usual Mail alone. */
export const SNOOZED_REFUSED_NOTE = "Gmail didn't take the Usual Mail/Snoozed label, so the snooze is kept in Usual Mail only.";

/** The most messages `messages.batchModify` takes (Google's reference, read 2026-12-24). */
const BATCH = 1_000;

/** The labels an op puts on and takes off, and what of it Gmail refused to make a label for (the snooze, a task). */
interface Change {
  add: string[];
  remove: string[];
  withoutSnoozed?: true;
  withoutTask?: true;
}

type Planned = Asked & { change: Change };

export async function applyGmail(client: GmailClient, labels: LabelBook, ops: ProviderOp[]): Promise<ProviderOpResult[]> {
  labels.reset();
  const results = new Array<ProviderOpResult>(ops.length);
  /** Set by what would stop any request: nothing after it would go through, and each try waits long. */
  let stopped: { error: unknown } | undefined;
  /** Runs `work` unless all is stopped; what stopped it or went wrong with it, or nothing. */
  const attempt = async (work: () => Promise<void>): Promise<{ error: unknown } | undefined> => {
    if (stopped) return stopped;
    try {
      await work();
      return undefined;
    } catch (error) {
      if (stopsAll(error)) stopped = { error };
      return { error };
    }
  };
  for (const stretch of stretches(ops)) {
    const planned: Planned[] = [];
    for (const { op, at } of stretch) {
      const refused = await attempt(async () => void planned.push({ op, at, change: await changeOf(labels, op) }));
      if (refused) results[at] = failed(refused.error);
    }
    const alike = ({ op, change }: Planned) => JSON.stringify([op.op, change.add, change.remove]);
    for (const group of groupsBy(planned, alike, BATCH)) {
      if (group.length * costAlone(group[0]!.op) > COST.messagesBatchModify) {
        const refused = await attempt(() => applyTogether(client, group));
        // What would stop any request stops these. Anything else may be about one of the messages: asked for each, only
        // that one is refused.
        if (!refused || failsTheBatch(refused.error)) {
          for (const one of group) results[one.at] = refused ? failed(refused.error) : done(one);
          continue;
        }
      }
      for (const one of group) {
        const refused = await attempt(() => applyOne(client, one));
        results[one.at] = refused ? failed(refused.error) : done(one);
      }
    }
  }
  return results;
}

/** Whether nothing asked after this error would go through. An internal error (500) may be about the one message. */
function stopsAll(error: unknown): boolean {
  return failsTheBatch(error) && !(error instanceof GmailApiError && error.status === 500);
}

/** Applies ops that change the same labels in one request. */
async function applyTogether(client: GmailClient, group: readonly Planned[]): Promise<void> {
  const { op, change } = group[0]!;
  const { add, remove } = together(op, change);
  await client.request("POST", "/messages/batchModify", {
    cost: COST.messagesBatchModify,
    body: { ids: group.map((one) => one.op.ref), addLabelIds: add, removeLabelIds: remove },
  });
}

async function applyOne(client: GmailClient, { op, change }: Planned): Promise<void> {
  const path = `/messages/${encodeURIComponent(op.ref)}`;
  if (op.op === "trash") {
    await client.request("POST", `${path}/trash`, { cost: COST.messagesTrash });
    return;
  }
  if (op.op === "untrash") {
    // Google doesn't say which labels untrashing restores, so the destination is set right after it.
    await client.request("POST", `${path}/untrash`, { cost: COST.messagesUntrash });
  }
  await client.request("POST", `${path}/modify`, { cost: COST.messagesModify, body: { addLabelIds: change.add, removeLabelIds: change.remove } });
}

/** What `applyOne` costs. */
function costAlone(op: ProviderOp): number {
  if (op.op === "trash") return COST.messagesTrash;
  return op.op === "untrash" ? COST.messagesUntrash + COST.messagesModify : COST.messagesModify;
}

/** The same as labels alone: TRASH is one that may be put on and taken off by hand (Google's label guide). */
function together(op: ProviderOp, { add, remove }: Change): Pick<Change, "add" | "remove"> {
  if (op.op === "trash") return { add: ["TRASH"], remove: ["INBOX"] };
  return { add, remove: op.op === "untrash" ? [...remove, "TRASH"] : remove };
}

/** What an op changes of a message's labels, trash aside. Makes the labels that aren't there yet. */
async function changeOf(labels: LabelBook, op: ProviderOp): Promise<Change> {
  const add: string[] = [];
  const remove: string[] = [];
  const change: Change = { add, remove };
  if (op.op === "trash") return change;
  if (op.op === "seen") {
    (op.seen ? remove : add).push("UNREAD");
    return change;
  }
  // A placed message is where Usual Mail sorted it, so not spam; as with IMAP, where it leaves Junk.
  remove.push("SPAM");
  // A write that only labels leaves INBOX alone, so it can't undo an archive the person just made in Gmail.
  if (!(op.op === "place" && op.keepInbox)) (op.inInbox ? add : remove).push("INBOX");
  const existing = await labels.ids();
  for (const category of FILED_CATEGORIES) {
    if (category === op.category) add.push(await labels.ensure(category));
    else if (existing[category]) remove.push(existing[category]!);
  }
  // Notifications' old label beside today's: a message written moves to today's name, never left without one.
  if (existing.notification_old && !add.includes(existing.notification_old)) remove.push(existing.notification_old);
  if (op.screened) add.push(await labels.ensure("screening"));
  else if (existing.screening) remove.push(existing.screening);
  for (const stack of STACKS) {
    if (stack === op.stack) add.push(await labels.ensure(stack));
    else if (existing[stack]) remove.push(existing[stack]!);
  }
  if (op.snoozed) {
    // A name Gmail won't take mustn't stop the write: the rest goes through, and the server keeps the snooze.
    const snoozed = await labels.ensureOrRefused("snoozed");
    if (snoozed) add.push(snoozed);
    else change.withoutSnoozed = true;
  } else if (existing.snoozed) remove.push(existing.snoozed);
  if (op.task) {
    // As for the snooze: a name Gmail won't take mustn't stop the write; the task holds in Usual Mail.
    const task = await labels.ensureOrRefused("tasks");
    if (task) add.push(task);
    else change.withoutTask = true;
  } else if (existing.tasks) remove.push(existing.tasks);
  return change;
}

function done({ op, change }: Planned): ProviderOpResult {
  return {
    ok: true,
    ref: op.ref,
    ...(change.withoutSnoozed && { note: SNOOZED_REFUSED_NOTE, withoutSnoozed: true }),
    // A Tasks label Gmail won't take leaves the task in Usual Mail alone: no note, the task itself is unharmed.
    ...(change.withoutTask && { withoutTask: true }),
  };
}

function failed(error: unknown): ProviderOpResult {
  return { ok: false, error: describe(error) };
}

function describe(error: unknown): string {
  if (error instanceof GmailApiError && error.status === 404) return "Gmail no longer has this message.";
  return (error as Error)?.message ?? String(error);
}
