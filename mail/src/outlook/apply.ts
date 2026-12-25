/**
 * Writing Usual Mail's changes back to Outlook: categories for what Gmail has labels for, `isRead` for seen, and moves
 * between the Inbox, the Archive and Deleted Items. A message the person filed into another folder stays there unless
 * the server asks for the inbox (docs/contract-sync.md, "Outlook"); the result then says which folder it was taken from,
 * and the server sends it back there. Refs are immutable ids, so a move keeps them.
 *
 * All changes to one message are worked out together from where it is now, then written in at most one update and one
 * move. The messages go through all of that twenty at a time, so what one twenty was told stands whatever breaks after
 * it, and what somebody changes in Outlook meanwhile is seen by those still to come.
 */
import type { ProviderOp, ProviderOpResult } from "@usualmail/core";
import type { Names } from "../names.ts";
import { BATCH_SIZE, errorOf, hasCode, isOk, messageUrl, queryOf, type GraphAnswer, type GraphCall, type GraphClient } from "./client.ts";
import type { FolderBook, Role } from "./folders.ts";
import type { GraphMessage } from "./messages.ts";
import { categoriesFor } from "./placement.ts";

export interface ApplyContext {
  client: GraphClient;
  book: FolderBook;
  names: Names;
  /** Filled with the messages taken out of Deleted Items here: the server holds them, so they come back as changes. */
  restored: Set<string>;
}

const GONE = "Outlook no longer has this message.";
/** How many messages taken out of Deleted Items are remembered until a sync has seen them. */
const RESTORED_KEPT = 2000;

type Destination = "inbox" | "archive" | "deleteditems";

/** What is to be written to one message. */
interface Change {
  isRead?: boolean;
  categories?: string[];
  to?: Destination;
  /** The person's own folder it goes to in place of the archive. */
  folder?: string;
  /** Such a folder it is taken from by this move. */
  from?: string;
  /** It leaves Deleted Items by this. */
  restores?: boolean;
}

/** One message, with the ops for it by their position. */
interface Work {
  ref: string;
  ops: number[];
}

/** Says what became of all the ops for one message. */
type Finish = (work: Work, result: ProviderOpResult) => void;

export async function applyOutlook(context: ApplyContext, ops: readonly ProviderOp[]): Promise<ProviderOpResult[]> {
  const results = new Map<number, ProviderOpResult>();
  const byRef = new Map<string, Work>();
  ops.forEach(({ ref }, index) => {
    const work = byRef.get(ref) ?? { ref, ops: [] };
    work.ops.push(index);
    byRef.set(ref, work);
  });
  const finish: Finish = (work, result) => {
    for (const index of work.ops) results.set(index, result);
  };
  let why = "Outlook gave no answer for this change.";
  try {
    // A folder mail goes back to may have been deleted since, or thrown away: then it isn't one to file mail in.
    if (ops.some((op) => "folder" in op && op.folder !== undefined)) await context.book.read();
    const works = [...byRef.values()];
    const again: Work[] = [];
    for (let from = 0; from < works.length; from += BATCH_SIZE) again.push(...await write(context, ops, works.slice(from, from + BATCH_SIZE), finish, true));
    // Changed by someone else in between: once more from where they are now.
    if (again.length) {
      await context.book.read();
      for (let from = 0; from < again.length; from += BATCH_SIZE) await write(context, ops, again.slice(from, from + BATCH_SIZE), finish, false);
    }
  } catch (error) {
    // Nothing more can be reached: whatever isn't written yet failed for that.
    why = (error as Error)?.message ?? String(error);
  }
  return ops.map((_, index) => results.get(index) ?? failed(why));
}

/** Writes the ops of at most twenty messages; returns those to try once more. What became of the others is said through `finish`. */
async function write(context: ApplyContext, ops: readonly ProviderOp[], works: readonly Work[], finish: Finish, again: boolean): Promise<Work[]> {
  const { client } = context;
  const retry: Work[] = [];
  const settle = (work: Work, answer: GraphAnswer): boolean => {
    if (isOk(answer)) return true;
    if (again && (answer.status === 409 || answer.status === 412)) retry.push(work);
    else finish(work, failed(describe(answer)));
    return false;
  };

  const placed = works.filter((work) => work.ops.some((index) => ops[index]!.op !== "seen"));
  const states = await client.batch(placed.map(({ ref }) => ({ method: "GET", url: messageUrl(ref) + queryOf({ $select: "id,parentFolderId,categories" }) })));
  const there = new Map(placed.map((work, index) => [work, states[index]!]));
  const changes = new Map<Work, Change>();
  for (const work of works) {
    const state = there.get(work);
    if (state && !settle(work, state)) continue;
    changes.set(work, await changeFor(context, work.ops.map((index) => ops[index]!), state?.body as GraphMessage | undefined));
  }

  const folders = await destinations(context, changes, finish);
  const updates = [...changes].filter(([, change]) => change.isRead !== undefined || change.categories !== undefined);
  const updated = await client.batch(updates.map(([{ ref }, { isRead, categories }]): GraphCall => ({
    method: "PATCH", url: messageUrl(ref), json: { ...(isRead !== undefined && { isRead }), ...(categories && { categories }) },
  })));
  updates.forEach(([work], index) => {
    if (!settle(work, updated[index]!)) changes.delete(work);
  });
  for (const [work, change] of changes) if (change.to === undefined) finish(work, { ok: true, ref: work.ref });

  const moves = [...changes].filter(([, change]) => change.to !== undefined);
  const moved = await client.batch(moves.map(([{ ref }, { to, folder }]): GraphCall => ({
    method: "POST", url: `${messageUrl(ref)}/move`, json: { destinationId: folder ?? folders.get(to!) },
  })));
  moves.forEach(([work, change], index) => {
    const answer = moved[index]!;
    // It was there a moment ago: the folder may be what is gone.
    if (again && answer.status === 404) retry.push(work);
    else if (settle(work, answer)) {
      const ref = (answer.body as GraphMessage | undefined)?.id ?? work.ref;
      finish(work, { ok: true, ref, ...(change.from !== undefined && { from: change.from }) });
      if (change.restores) remember(context.restored, ref);
    }
  });
  return retry;
}

/** What several ops for one message come to, from where it is now. */
async function changeFor(context: ApplyContext, ops: readonly ProviderOp[], state: GraphMessage | undefined): Promise<Change> {
  const change: Change = {};
  const categories = state?.categories ?? [];
  const began: Role | null = state?.parentFolderId === undefined ? null : await context.book.roleOf(state.parentFolderId);
  let role: Role = began ?? "other";
  const go = (to: Destination, now: Role, folder?: string) => {
    change.to = to;
    change.folder = folder;
    role = now;
  };
  for (const op of ops) {
    if (op.op === "seen") change.isRead = op.seen;
    else if (op.op === "trash") {
      if (role !== "trash") go("deleteditems", "trash");
    } else {
      const wanted = categoriesFor(change.categories ?? categories, op, context.names);
      if (wanted) change.categories = wanted;
      if (op.op === "untrash" && role === "trash") {
        if (op.inInbox) go("inbox", "inbox");
        else go("archive", "other", await ownFolder(context, op.folder));
      }
      // What the person deleted stays deleted, and what the mailbox sent stays in Sent Items.
      else if (role === "trash" || role === "sent" || (op.op === "place" && op.keepInbox)) continue;
      else if (op.inInbox && role !== "inbox") go("inbox", "inbox");
      else if (!op.inInbox && (role === "inbox" || role === "spam")) go("archive", "other", await ownFolder(context, op.folder));
    }
  }
  // There already, or back where it began.
  const back = change.folder !== undefined && change.folder === state?.parentFolderId;
  if (back || (change.to === "inbox" && began === "inbox") || (change.to === "deleteditems" && began === "trash")) delete change.to;
  if (began === "trash" && change.to !== undefined) change.restores = true;
  if (began === "other" && change.to !== undefined) change.from = state?.parentFolderId;
  return change;
}

/** The folder a message was taken from, while it is still one for filed mail. */
async function ownFolder({ book }: ApplyContext, folder: string | undefined): Promise<string | undefined> {
  return folder !== undefined && await book.roleOf(folder) === "other" ? folder : undefined;
}

/** The folders the moves go to. An archive that can't be found or made fails only the moves to it. */
async function destinations(context: ApplyContext, changes: Map<Work, Change>, finish: Finish): Promise<Map<Destination, string>> {
  const folders = new Map<Destination, string>();
  for (const to of new Set([...changes.values()].filter((change) => change.folder === undefined).map((change) => change.to))) {
    if (to === undefined) continue;
    let error: string | undefined;
    try {
      const id = to === "archive" ? await context.book.archive() : await context.book.id(to);
      if (id !== undefined) folders.set(to, id);
      else error = "Outlook has no folder to move this message to.";
    } catch (cause) {
      error = (cause as Error).message;
    }
    if (error === undefined) continue;
    for (const [work, change] of changes) {
      if (change.to !== to || change.folder !== undefined) continue;
      finish(work, failed(error));
      changes.delete(work);
    }
  }
  return folders;
}

function remember(restored: Set<string>, ref: string): void {
  restored.add(ref);
  for (const oldest of restored) {
    if (restored.size <= RESTORED_KEPT) return;
    restored.delete(oldest);
  }
}

function failed(error: string): ProviderOpResult {
  return { ok: false, error };
}

function describe(answer: GraphAnswer): string {
  return answer.status === 404 || hasCode(answer, "ErrorInvalidIdMalformed") ? GONE : errorOf(answer).message;
}
