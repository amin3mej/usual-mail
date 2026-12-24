/**
 * Sync for Outlook. The first one lists the window newest first (listing.ts); from then on each folder's list of
 * changes is followed (visit.ts). Everything needed to go on is in the cursor (cursor.ts). When Graph no longer knows a
 * folder's place, or a folder is gone with the mail that was in it, the window is listed again with `reset`.
 */
import type { SyncBatch } from "@usualmail/core";
import { isBin } from "./check.ts";
import { BATCH_SIZE } from "./client.ts";
import { decodeOutlookCursor, type FolderState, type OutlookCursor } from "./cursor.ts";
import { beginBaseline, pageCall, readPage } from "./delta.ts";
import type { FolderNode, Role } from "./folders.ts";
import { countWindow, DAY, listWindow, type SyncContext } from "./listing.ts";
import { secondsOf, timeOf } from "./time.ts";
import { boundaryAt, PlaceLost, visit } from "./visit.ts";

export const DEFAULT_OUTLOOK_LIMIT = 50;
/** Taken off a time that is compared with Outlook's, which come in whole seconds from another clock. */
const MARGIN = 60;
/** How long before a tour of the folders the list of them may have been read. */
const HOUR = 3600;

export async function syncOutlook(context: SyncContext, cursor: string | null, limit: number): Promise<SyncBatch> {
  const state = cursor === null ? await begin(context) : decodeOutlookCursor(cursor);
  if (state.listing) return listWindow(context, state, limit);
  try {
    if (!state.due && isStale(context, state) && (await readFolders(context, state))) return await listAgain(context, state, limit);
    return await visit(context, state, limit);
  } catch (error) {
    if (!(error instanceof PlaceLost)) throw error;
    // From the cursor as it came: what this call already took from other folders wasn't reported, and is told again.
    const again = decodeOutlookCursor(cursor!);
    await readFolders(context, again);
    await forgetLost(context, again, error.full);
    return listAgain(context, again, limit);
  }
}

/** A first sync: the folders, each still to be given a place, and the window to list. */
async function begin(context: SyncContext): Promise<OutlookCursor> {
  const tree = await context.book.read();
  // After an answer, which tells Microsoft's time: mail judged by a clock that runs ahead would pass for sent already.
  const now = Math.floor(context.client.now() / 1000);
  const total = await countWindow(context.client, context.since, undefined);
  const boundary = boundaryAt(now);
  const folders = [...tree.values()].filter(isSynced).sort((a, b) => Number(b.main) - Number(a.main)).map((node) => {
    const folder: FolderState = { id: node.id, role: node.role, ...(node.main && { main: true as const }) };
    beginBaseline(folder, filterFor(context, node, context.since));
    return folder;
  });
  return {
    ...(context.since !== undefined && { since: timeOf(context.since) }),
    boundary,
    foldersAt: now,
    folders,
    listing: { sent: 0, ...(total !== undefined && { total }), placed: now - MARGIN, boundary },
  };
}

function isSynced(node: FolderNode): node is FolderNode & { role: Role } {
  return node.role !== null;
}

/** A folder with more mail than a filter may leave out is first read only from the window's start, to begin sooner. */
function filterFor(context: SyncContext, node: FolderNode | undefined, since: number | undefined): number | undefined {
  return node && node.size > context.tuning.filterCap ? since : undefined;
}

function isStale(context: SyncContext, state: OutlookCursor): boolean {
  return context.client.now() - state.foldersAt * 1000 >= context.tuning.folderRefreshMs;
}

/**
 * Reads the folders again: new ones are followed from their beginning, and so is one that got another part (moved into
 * Deleted Items with its mail, or out of it), since its mail changed place without changing itself. Returns whether one
 * is gone: which messages went with it isn't known, so the window has to be listed again.
 */
async function readFolders(context: SyncContext, state: OutlookCursor): Promise<boolean> {
  const tree = await context.book.read();
  state.foldersAt = Math.floor(context.client.now() / 1000);
  const kept: FolderState[] = [];
  for (const folder of state.folders) {
    const node = tree.get(folder.id);
    if (!node || !isSynced(node)) continue;
    if (folder.old !== undefined || node.role === folder.role) {
      kept.push(folder);
      continue;
    }
    // Read twice more for what left it: the second time surely after the new entry's place was taken.
    if (folder.link !== undefined) kept.push({ id: folder.id, role: folder.role, link: folder.link, old: 2 });
    const comesOut = isBin(folder.role) && !isBin(node.role);
    kept.push({ id: folder.id, role: node.role, ...(folder.main && { main: true as const }), ...(comesOut && { whole: true as const }) });
  }
  const known = new Set(kept.map(({ id }) => id));
  const gone = state.folders.some(({ id }) => !known.has(id));
  for (const node of tree.values()) {
    if (isSynced(node) && !known.has(node.id)) kept.push({ id: node.id, role: node.role, ...(node.main && { main: true as const }) });
  }
  state.folders = kept;
  return gone;
}

/** Finds every folder whose link Graph no longer knows, so one new listing makes up for all of them, and `full`'s. */
async function forgetLost(context: SyncContext, state: OutlookCursor, full: string | undefined): Promise<void> {
  const linked = state.folders.filter((folder) => folder.link !== undefined);
  const lost = new Set<FolderState>();
  for (let from = 0; from < linked.length; from += BATCH_SIZE) {
    const asked = linked.slice(from, from + BATCH_SIZE);
    const answers = await context.client.batch(asked.map((folder) => pageCall(folder.id, folder.link, undefined, 1)));
    for (const [index, folder] of asked.entries()) if (readPage(answers[index]!, undefined) === "lost") lost.add(folder);
  }
  for (const folder of lost) delete folder.link;
  state.folders = state.folders.filter((folder) => !(folder.old !== undefined && lost.has(folder)));
  const unfiltered = state.folders.find((folder) => folder.id === full && folder.old === undefined);
  if (unfiltered) beginBaseline(unfiltered, undefined);
}

/** Begins a listing of the whole window. Folders without a place are given one first, so nothing after it is missed. */
async function listAgain(context: SyncContext, state: OutlookCursor, limit: number): Promise<SyncBatch> {
  const tree = await context.book.tree();
  for (const folder of state.folders) {
    delete folder.toured;
    // One that came out of Deleted Items is read from its beginning after the listing, and sent whole.
    if (folder.link === undefined && !folder.baseline && !folder.whole) beginBaseline(folder, filterFor(context, tree.get(folder.id), secondsOf(state.since)));
  }
  // The others' places are as old as the last tour that looked at all of them.
  const fresh = state.folders.every((folder) => folder.baseline);
  state.listing = {
    again: true,
    sent: 0,
    placed: fresh ? state.foldersAt - MARGIN : (state.next ?? state.boundary) + DAY - HOUR,
    boundary: boundaryAt(Math.floor(context.client.now() / 1000)),
  };
  delete state.due;
  delete state.tour;
  // Everything recent is sent whole again by the listing, and noted then.
  delete state.sent;
  return listWindow(context, state, limit);
}
