/**
 * The window listed newest first, from the whole mailbox at once: for the first sync, and again after a folder's place
 * was lost. Every batch asks Graph for the mail received up to the second the last batch ended in, leaving out what was
 * already sent from that second, so nothing but that place has to be kept and mail that arrives or moves meanwhile
 * shifts nothing.
 *
 * The folders' places are taken before it begins (delta.ts), so whatever changes while it runs is found after it.
 */
import type { ProviderChange, ProviderMessage, SyncBatch, SyncProgress } from "@usualmail/core";
import { isBin, noteForCheck } from "./check.ts";
import { errorOf, isOk, pathOf, queryOf, type GraphClient } from "./client.ts";
import { append, countOf, encodeOutlookCursor, hashOf, holds, type Listing, type OutlookCursor } from "./cursor.ts";
import { FILTER_CAP, readBaselines } from "./delta.ts";
import type { FolderBook, Role } from "./folders.ts";
import { readMessage, STATE_FIELDS, type GraphMessage, type ReadContext } from "./messages.ts";
import { placementOf, roleIn } from "./placement.ts";
import { newestOf, secondsOf, timeOf } from "./time.ts";

export interface SyncContext extends ReadContext {
  book: FolderBook;
  /** Messages this provider took out of Deleted Items itself, which the server therefore holds. */
  restored: Set<string>;
  /** The window as the server has it now, in seconds. */
  since: number | undefined;
  tuning: Tuning;
  onProgress?: (progress: SyncProgress) => void;
}

export interface Tuning {
  /** How long the list of folders is good for. */
  folderRefreshMs: number;
  /** How many messages a filtered delta query returns at most; a folder with more is first read with a filter. */
  filterCap: number;
  /** With more folders than this, each visit looks at Outlook's own and some of the others in turn. */
  foldersPerVisit: number;
}

export const DEFAULT_TUNING: Tuning = { folderRefreshMs: 5 * 60_000, filterCap: FILTER_CAP, foldersPerVisit: 80 };

/** How many messages sent lately are known by their hash. */
export const SENT_KEPT = 500;
export const DAY = 24 * 60 * 60;
/** Graph's largest page. */
const LARGEST_PAGE = 1000;

/** A message with what the folder it is in means. */
export interface Placed {
  message: GraphMessage;
  role: Role;
}

/** The next batch of the listing. Its last one ends it, and the folders' changes are next. */
export async function listWindow(context: SyncContext, state: OutlookCursor, limit: number): Promise<SyncBatch> {
  const { client } = context;
  const listing = state.listing!;
  await narrow(context, state, listing);
  if (!(await readBaselines(client, state.folders, context.tuning.filterCap))) return batch(state, { more: true, ...progressOf(listing) });

  const opening = listing.at === undefined;
  const { picks, skipped, end } = await next(context, state, listing, limit);
  const now = client.now();
  const whole = picks.filter((pick) => !listing.again || mayBeNew(pick, state.boundary - DAY, now));
  const changed = picks.filter((pick) => !whole.includes(pick)).map(({ message, role }) => changeOf(context, message, role));
  let done = 0;
  const { upserted, gone } = await readAll(context, whole, () => {
    done++;
    if (!listing.again && listing.total !== undefined) context.onProgress?.({ sent: listing.sent + done, total: Math.max(listing.total, listing.sent + done) });
  });
  for (const { message, role } of picks) {
    if (gone.includes(message.id)) continue;
    const newest = newestOf(message, now) ?? Infinity;
    if (newest >= listing.boundary && countOf(state.sent) < SENT_KEPT) state.sent = append(state.sent, hashOf(message.id), SENT_KEPT);
    // Newer to its folder than the folder's place, or in one that has none: that folder may never tell when it goes.
    const changed = secondsOf(message.lastModifiedDateTime) ?? Infinity;
    if (Math.max(newest, changed) >= listing.placed || !state.folders.some(({ id }) => id === message.parentFolderId)) {
      noteForCheck(state, message.id, role, false);
    }
  }
  listing.sent += upserted.length;
  // Drafts and mail that went meanwhile were counted, and are none of it.
  if (listing.total !== undefined) listing.total = end ? listing.sent : Math.max(listing.sent, listing.total - skipped - (whole.length - upserted.length));
  if (end) {
    state.boundary = listing.boundary;
    delete state.next;
    delete state.listing;
  }
  return batch(state, { upserted, ...(changed.length && { changed }), ...(listing.again && opening && { reset: true }), more: !end, ...progressOf(listing) });
}

/**
 * After losing its place, whether the server may not have a message that is listed again: one dated from some time
 * before the last good look at every folder on, or changed since then and not in a bin. Such a one may have come out of
 * Junk Email or Deleted Items, where the server didn't take it.
 */
function mayBeNew({ message, role }: Placed, from: number, now: number): boolean {
  if ((newestOf(message, now) ?? Infinity) >= from) return true;
  return !isBin(role) && (secondsOf(message.lastModifiedDateTime) ?? Infinity) >= from;
}

export function batch(state: OutlookCursor, parts: Partial<SyncBatch> & { more: boolean }): SyncBatch {
  return { upserted: [], removed: [], ...parts, cursor: encodeOutlookCursor(state) };
}

function progressOf(listing: Listing): { progress?: SyncProgress } {
  return listing.again || listing.total === undefined ? {} : { progress: { sent: listing.sent, total: listing.total } };
}

export function changeOf(context: ReadContext, message: GraphMessage, role: Role): ProviderChange {
  return { ref: message.id, seen: message.isRead === true, placement: placementOf(role, message.categories ?? [], context.names) };
}

/** Reads messages whole, a few at a time; `gone` are those Outlook no longer had. */
export async function readAll(context: ReadContext, placed: readonly Placed[], onRead?: () => void): Promise<{ upserted: ProviderMessage[]; gone: string[] }> {
  const read = await Promise.all(placed.map(async ({ message, role }) => {
    const whole = await readMessage(context, message, role);
    onRead?.();
    return whole;
  }));
  return {
    upserted: read.filter((message): message is ProviderMessage => message !== undefined),
    gone: placed.filter((_, index) => read[index] === undefined).map(({ message }) => message.id),
  };
}

/** The next messages of the listing, at most `limit`, moving its place past them. */
async function next(context: SyncContext, state: OutlookCursor, listing: Listing, limit: number): Promise<{ picks: Placed[]; skipped: number; end: boolean }> {
  const from = listing.from ?? secondsOf(state.since);
  const picks: Placed[] = [];
  let skipped = 0;
  // One more than needed shows whether anything is left.
  const top = Math.min(LARGEST_PAGE, limit + countOf(listing.same) + 1);
  let url: string | undefined = `/me/messages${queryOf({
    $filter: windowFilter(from, listing.at === undefined ? undefined : listing.at + 1),
    $orderby: "receivedDateTime desc",
    $select: `${STATE_FIELDS},lastModifiedDateTime`,
    $top: top,
  })}`;
  while (url !== undefined) {
    const page: { value?: GraphMessage[]; "@odata.nextLink"?: string } = await context.client.request({ method: "GET", url });
    for (const message of page.value ?? []) {
      const second = secondsOf(message.receivedDateTime) ?? listing.at ?? 0;
      const hash = hashOf(message.id);
      // Sent already. Never back to a later second, whatever Graph's rounding does, so the listing always ends.
      if (listing.at !== undefined && (second > listing.at || (second === listing.at && holds(listing.same, hash)))) continue;
      if (picks.length === limit) return { picks, skipped, end: false };
      if (second !== listing.at) {
        listing.at = second;
        delete listing.same;
      }
      listing.same = append(listing.same, hash, Infinity);
      const role = message.isDraft ? null : await roleIn(context, state, message.parentFolderId);
      if (role === null) skipped++;
      else picks.push({ message, role });
    }
    const link = page["@odata.nextLink"];
    url = link === undefined ? undefined : pathOf(link);
  }
  return { picks, skipped, end: true };
}

/** Takes a window the person made smaller while the first sync is under way. One made larger changes nothing. */
async function narrow(context: SyncContext, state: OutlookCursor, listing: Listing): Promise<void> {
  const from = listing.from ?? secondsOf(state.since);
  if (listing.again || context.since === undefined || (from !== undefined && context.since <= from)) return;
  listing.from = context.since;
  if (listing.total === undefined) return;
  const left = await countWindow(context.client, context.since, listing.at);
  if (left === undefined) delete listing.total;
  else listing.total = listing.sent + left;
}

/** How many messages were received in a window, or undefined when Graph doesn't say. */
export async function countWindow(client: GraphClient, from: number | undefined, before: number | undefined): Promise<number | undefined> {
  const query = queryOf({ $filter: windowFilter(from, before), $count: "true", $select: "id", $top: 1 });
  const answer = await client.answer({ method: "GET", url: `/me/messages${query}` });
  if (answer.status >= 500 || answer.status === 429) throw errorOf(answer);
  const count = isOk(answer) ? (answer.body as { "@odata.count"?: unknown } | undefined)?.["@odata.count"] : undefined;
  return typeof count === "number" && count >= 0 ? count : undefined;
}

function windowFilter(from: number | undefined, before: number | undefined): string | undefined {
  const parts = [
    ...(from === undefined ? [] : [`receivedDateTime ge ${timeOf(from)}`]),
    ...(before === undefined ? [] : [`receivedDateTime lt ${timeOf(before)}`]),
  ];
  return parts.length ? parts.join(" and ") : undefined;
}
