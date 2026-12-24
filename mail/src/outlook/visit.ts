/**
 * What changed since the last sync, folder by folder: each folder's list of changes read to its end, the messages they
 * name put together (one that moved is named by two folders), and each sent whole when the server doesn't have it or
 * may not, else as `changed`.
 *
 * The server says nothing of what it holds, so that is worked out: a message dated before the cursor's `boundary` was
 * sent already or is outside the window; a later one was sent when its hash is among the last ones sent. Mail that comes
 * out of Junk Email or Deleted Items goes whole, since the server doesn't store what arrives there. In doubt a message
 * goes whole, which costs a request and changes nothing.
 */
import type { SyncBatch } from "@usualmail/core";
import { checkAgain, forget, isBin, notedInBin, noteForCheck } from "./check.ts";
import { BATCH_SIZE, GraphError, GraphUnreachable, isOk, messageUrl, queryOf, refusalOf, type GraphAnswer } from "./client.ts";
import { append, hashOf, holds, Mark, unmark, without, type FolderState, type OutlookCursor } from "./cursor.ts";
import { isFull, PAGE, pageCall, readPage, type Entry, type Page } from "./delta.ts";
import type { Role } from "./folders.ts";
import { batch, changeOf, DAY, readAll, SENT_KEPT, type Placed, type SyncContext } from "./listing.ts";
import { STATE_FIELDS, type GraphMessage } from "./messages.ts";
import { roleIn } from "./placement.ts";
import { newestOf, secondsOf } from "./time.ts";

/** How many messages lately reported removed are known by their hash. */
const REMOVED_KEPT = 200;
/** Batches of pages one call reads: a page can be empty and still not be the last. */
const ROUNDS = 25;
/** Pages of the unfiltered walk read in one visit. */
const WALK_PAGES = 10;

/** Graph no longer knows a folder's link, or it says no more of new mail: changes are lost, so the window is listed again. */
export class PlaceLost extends Error {
  /** The folder whose filtered link has said as much as one ever does: it needs one without a filter. */
  readonly full: string | undefined;

  constructor(full?: string) {
    super("A folder's place is lost.");
    this.full = full;
  }
}

/** One message the folders' changes named. */
interface Seen {
  /** Where a page said it is, and what it said of it. */
  there: Array<{ role: Role; entry: Entry }>;
  /** What the folders were that it left. */
  left: Set<Role>;
  /** To send whole, whatever its dates say. */
  whole: boolean;
  /** Outlook didn't give it at the last visit. */
  tried: boolean;
  /** An earlier call knew it only by the folder it left. */
  elsewhere: boolean;
}

/** When everything dated before a time was sent: a day before the tour that saw it began, as mail can show up late. */
export function boundaryAt(began: number): number {
  return Math.floor((began - DAY) / 3600) * 3600;
}

export async function visit(context: SyncContext, state: OutlookCursor, limit: number): Promise<SyncBatch> {
  const { client, tuning } = context;
  const found = new Map<string, Seen>();
  takeCarried(state, found, limit);
  state.due ??= dueFolders(state.folders, tuning.foldersPerVisit);
  const size = Math.min(limit, PAGE);
  for (let round = 0, full = false; state.due.length && found.size < limit && !full && round < ROUNDS; round++) {
    const asked = state.due.slice(0, BATCH_SIZE);
    const folders = asked.map((index) => state.folders[index]!);
    const answers = await client.batch(folders.map((folder) => pageCall(folder.id, folder.link, folder.from, size)));
    // Once there is an answer, which tells Microsoft's time.
    state.tour ??= Math.floor(client.now() / 1000);
    const still: number[] = [];
    for (const [at, folder] of folders.entries()) {
      const page = readPage(answers[at]!, folder.link);
      if (page === "lost") throw new PlaceLost();
      if (page === "gone") {
        // Deleted, or it says so for now: the folders are read again before the next visit.
        folder.toured = true;
        if (folder.old !== undefined) folder.old = 0;
        state.foldersAt = 0;
        continue;
      }
      if (isFull(folder, page, tuning.filterCap)) throw new PlaceLost(folder.id);
      // What is in the folder is told by the entry for the part it has now.
      if (folder.old !== undefined) page.entries = page.entries.filter((entry) => entry["@removed"]);
      if (!fits(found, page, limit)) {
        // Asked for again in the next call: nothing of it was taken, so its place hasn't moved.
        full = true;
        still.push(asked[at]!);
      } else if (!take(state, found, folder, page)) still.push(asked[at]!);
    }
    state.due = [...still, ...state.due.slice(asked.length)];
  }
  carryOver(context, state, found, limit);
  const parts = await resolve(context, state, found);
  if (!state.due.length) {
    delete state.due;
    state.folders = state.folders.filter((folder) => folder.old !== 0);
    if (state.tour !== undefined && state.folders.every((folder) => folder.toured)) await endTour(context, state, state.tour);
    if (!state.carried) await walkUnfiltered(context, state);
  }
  return batch(state, { ...parts, more: state.due !== undefined || Boolean(state.carried?.some((marked) => !unmark(marked).tried)) });
}

/** Every folder was looked at since `began`: mail from before the tour before this one was sent. */
async function endTour(context: SyncContext, state: OutlookCursor, began: number): Promise<void> {
  for (const folder of state.folders) delete folder.toured;
  delete state.tour;
  state.boundary = Math.max(state.boundary, state.next ?? 0);
  state.next = boundaryAt(began);
  if (state.check) await checkAgain(context, state, began);
}

/** The folders to look at now: all of them, or with very many Outlook's own, new ones, and some still to see in this tour. */
function dueFolders(folders: readonly FolderState[], most: number): number[] {
  const all = folders.map((_, index) => index);
  if (folders.length <= most) return all;
  const always = all.filter((index) => folders[index]!.main || folders[index]!.link === undefined || folders[index]!.old !== undefined);
  const others = all.filter((index) => !always.includes(index) && !folders[index]!.toured);
  return [...always, ...others.slice(0, Math.max(1, most - always.length))];
}

function fits(found: ReadonlyMap<string, Seen>, page: Page, limit: number): boolean {
  const added = new Set(page.entries.map(({ id }) => id).filter((id) => !found.has(id))).size;
  return !added || !found.size || found.size + added <= limit;
}

/** Takes a page's messages and moves the folder's place past it. Returns whether that ended its round. */
function take(state: OutlookCursor, found: Map<string, Seen>, folder: FolderState, page: Page): boolean {
  for (const entry of page.entries) {
    const seen = found.get(entry.id) ?? { there: [], left: new Set<Role>(), whole: false, tried: false, elsewhere: false };
    found.set(entry.id, seen);
    if (entry["@removed"]) seen.left.add(folder.role);
    else {
      seen.there.push({ role: folder.role, entry });
      if (folder.whole && inWindow(state, entry)) seen.whole = true;
    }
  }
  folder.link = page.link;
  if (!page.done) return false;
  folder.toured = true;
  delete folder.whole;
  if (folder.old) folder.old--;
  if (folder.ready) {
    // This round began after the unfiltered walk ended, so everything before that walk's link has been reported.
    folder.link = folder.walk!;
    for (const key of ["from", "given", "walk", "ready"] as const) delete folder[key];
  }
  return true;
}

/** Whether a message is of the time the server was sent, so it may hold it. */
function inWindow(state: OutlookCursor, message: GraphMessage): boolean {
  const received = secondsOf(message.receivedDateTime);
  return received === undefined || state.since === undefined || received >= secondsOf(state.since)!;
}

function takeCarried(state: OutlookCursor, found: Map<string, Seen>, limit: number): void {
  const carried = state.carried ?? [];
  for (const marked of carried.slice(0, limit)) {
    const { id, whole, tried, elsewhere } = unmark(marked);
    found.set(id, { there: [], left: new Set(), whole, tried, elsewhere });
  }
  keep(state, carried.slice(limit));
}

/** What one page held beyond the limit, when Graph gave more than was asked for: kept for the next calls. */
function carryOver(context: SyncContext, state: OutlookCursor, found: Map<string, Seen>, limit: number): void {
  const over = [...found].slice(limit);
  for (const [id] of over) found.delete(id);
  keep(state, [...(state.carried ?? []), ...over.map(([id, seen]) => marked(context, id, seen))]);
}

/** A message as a later call needs to know it. */
function marked(context: SyncContext, id: string, seen: Seen, tried = false): string {
  const unheld = seen.whole || seen.left.has("spam") || (seen.left.has("trash") && !context.restored.has(id));
  return `${unheld ? Mark.whole : ""}${tried ? Mark.tried : ""}${isElsewhere(seen) ? Mark.elsewhere : ""}${id}`;
}

/** Whether only the folder it left told of it. */
function isElsewhere(seen: Seen): boolean {
  return seen.elsewhere || (seen.left.size > 0 && !seen.there.length);
}

function keep(state: OutlookCursor, carried: string[]): void {
  if (carried.length) state.carried = carried;
  else delete state.carried;
}

type Told = Pick<SyncBatch, "upserted" | "changed" | "removed">;

/** What became of each message: gone, somewhere that isn't synced, changed, or to be sent whole. */
async function resolve(context: SyncContext, state: OutlookCursor, found: ReadonlyMap<string, Seen>): Promise<Told> {
  const { client } = context;
  const asked = [...found].filter(([, seen]) => !settled(seen)).map(([id]) => id);
  const answers = await client.batch(asked.map((id) => ({ method: "GET", url: messageUrl(id) + queryOf({ $select: STATE_FIELDS }) })));
  const looked = new Map(asked.map((id, index) => [id, answers[index]!]));
  const now = client.now();
  const whole: Placed[] = [];
  const known: Placed[] = [];
  const removed: string[] = [];
  for (const [id, seen] of found) {
    const place = await placeOf(context, state, seen, looked.get(id));
    if (place === "gone") removed.push(id);
    else if (place instanceof GraphError) {
      // Everything else was answered, so it is about this message: once more at the next visit, then it is left.
      if (!seen.tried) keep(state, [...(state.carried ?? []), marked(context, id, seen, true)]);
    } else if (!place.message.isDraft) {
      (isWhole(context, state, seen, place, now) ? whole : known).push(place);
      if (isElsewhere(seen)) noteForCheck(state, id, place.role, true);
      else if (seen.there.length) forget(state, id);
    }
    if (seen.left.has("trash")) context.restored.delete(id);
  }
  const { upserted, gone } = await readAll(context, whole);
  for (const id of [...removed, ...gone]) {
    state.removed = append(state.removed, hashOf(id), REMOVED_KEPT);
    state.sent = without(state.sent, hashOf(id));
  }
  for (const { message } of whole) {
    if (gone.includes(message.id)) continue;
    state.removed = without(state.removed, hashOf(message.id));
    if ((newestOf(message, now) ?? Infinity) >= state.boundary) state.sent = append(state.sent, hashOf(message.id), SENT_KEPT);
  }
  const changed = known.map(({ message, role }) => changeOf(context, message, role));
  return { upserted, removed: [...removed, ...gone], ...(changed.length && { changed }) };
}

/** Whether the pages said all there is to know: in one folder, with its flags and dates. Graph may give only what changed. */
function settled(seen: Seen): boolean {
  const entry = seen.there[0]?.entry;
  if (!entry || seen.there.length > 1 || seen.left.size) return false;
  return typeof entry.isRead === "boolean" && Array.isArray(entry.categories) && typeof entry.isDraft === "boolean" &&
    typeof entry.conversationId === "string" && entry.receivedDateTime !== undefined && entry.createdDateTime !== undefined;
}

async function placeOf(context: SyncContext, state: OutlookCursor, seen: Seen, answer: GraphAnswer | undefined): Promise<Placed | "gone" | GraphError> {
  if (!answer) return { message: seen.there[0]!.entry, role: seen.there[0]!.role };
  if (!isOk(answer)) return refusalOf(answer);
  const message = answer.body as GraphMessage;
  const role = await roleIn(context, state, message.parentFolderId);
  // Moved to where nothing is synced: to the server it is gone.
  return role === null ? "gone" : { message, role };
}

function isWhole(context: SyncContext, state: OutlookCursor, seen: Seen, { message, role }: Placed, now: number): boolean {
  if (seen.whole || holds(state.removed, hashOf(message.id)) || (notedInBin(state, message.id) && !isBin(role))) return true;
  if (seen.left.has("spam") && role !== "spam") return true;
  if (seen.left.has("trash") && role !== "trash" && !context.restored.has(message.id)) return true;
  const newest = newestOf(message, now);
  return newest === undefined || (newest >= state.boundary && !holds(state.sent, hashOf(message.id)));
}

/**
 * A folder that was too large to read whole at first has a link that only follows mail received since the window began
 * and says at most 5,000 messages. In the background, some pages a visit, it is read without a filter, and the link from
 * that takes the first one's place. Old mail brought into the folder meanwhile, which the filter hides, is found here.
 */
async function walkUnfiltered(context: SyncContext, state: OutlookCursor): Promise<void> {
  const folder = state.folders.find((one) => one.from !== undefined && !one.ready && one.old === undefined);
  if (!folder) return;
  const now = context.client.now();
  try {
    for (let pages = 0; pages < WALK_PAGES && !folder.ready && !state.carried; pages++) {
      const page = readPage(await context.client.answer(pageCall(folder.id, folder.walk, undefined, PAGE)), folder.walk);
      if (page === "gone") return;
      if (page === "lost") {
        delete folder.walk;
        return;
      }
      folder.walk = page.link;
      if (page.done) folder.ready = true;
      const hidden = page.entries.filter((entry) => !entry["@removed"] && !entry.isDraft && (secondsOf(entry.receivedDateTime) ?? 0) < folder.from!);
      keep(state, hidden.filter((entry) => {
        const newest = newestOf(entry, now);
        return newest !== undefined && newest >= state.boundary && !holds(state.sent, hashOf(entry.id));
      }).map(({ id }) => Mark.whole + id));
    }
  } catch (error) {
    // This visit's changes don't wait for it: the next one goes on from the last page read.
    if (!(error instanceof GraphError || error instanceof GraphUnreachable)) throw error;
  }
}
