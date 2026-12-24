/**
 * One folder's list of changes, a page at a time (Graph's delta query): a first round names everything in the folder,
 * each later one what changed since. A round is a chain of links Graph gives, followed exactly as they come.
 */
import { BATCH_SIZE, errorOf, GraphDataError, hasCode, isOk, pathOf, queryOf, type GraphAnswer, type GraphCall, type GraphClient } from "./client.ts";
import type { FolderState } from "./cursor.ts";
import { STATE_FIELDS, type GraphMessage } from "./messages.ts";
import { timeOf } from "./time.ts";

/** Messages in one page, as asked for; Graph may give fewer. */
export const PAGE = 200;
/** A filtered delta query returns at most this many messages (Microsoft's limit). */
export const FILTER_CAP = 5000;
/** Batches of pages one call reads before it lets the server store how far it got. */
const ROUNDS = 10;

export interface Entry extends GraphMessage {
  /** Deleted, or moved out of the folder. */
  "@removed"?: unknown;
}

export interface Page {
  entries: Entry[];
  /** Where to go on: the round's next page, or, when it is `done`, the next round. */
  link: string;
  done: boolean;
}

/** The next page of a folder: by its link, or the first of its first round. */
export function pageCall(folder: string, link: string | undefined, from: number | undefined, size: number): GraphCall {
  const first = `/me/mailFolders/${encodeURIComponent(folder)}/messages/delta${queryOf({
    $select: STATE_FIELDS,
    $filter: from === undefined ? undefined : `receivedDateTime ge ${timeOf(from)}`,
  })}`;
  return { method: "GET", url: link ?? first, prefer: `odata.maxpagesize=${size}` };
}

/** The codes Graph gives, with some refusal or other, for a link it no longer knows. */
const LOST = ["syncStateNotFound", "syncStateInvalid", "resyncRequired"];

/** The page, `lost` when Graph no longer knows the link, or `gone` when the folder isn't there any more. */
export function readPage(answer: GraphAnswer, asked: string | undefined): Page | "lost" | "gone" {
  if (answer.status === 410 || (answer.status >= 400 && answer.status < 500 && hasCode(answer, ...LOST))) return "lost";
  if (answer.status === 404) return "gone";
  if (!isOk(answer)) throw errorOf(answer);
  const body = answer.body as { value?: Entry[]; "@odata.nextLink"?: string; "@odata.deltaLink"?: string } | undefined;
  const next = body?.["@odata.nextLink"];
  const link = pathOf(next ?? body?.["@odata.deltaLink"]);
  const entries = (body?.value ?? []).filter((entry) => typeof entry?.id === "string");
  // The same page for ever would never let the sync end.
  if (next && link === asked && !entries.length) throw new GraphDataError("Microsoft gave the same page of changes again.");
  return { entries, link, done: !next };
}

/**
 * Reads the first rounds of the folders that have none yet (`baseline`), only to have a place to go on from: what is in
 * them comes from the listing, which begins once these are done, so no change made meanwhile is missed. Returns false
 * when there is more to read, in another call.
 */
export async function readBaselines(client: GraphClient, folders: FolderState[], cap = FILTER_CAP): Promise<boolean> {
  for (let round = 0; round < ROUNDS; round++) {
    const pending = folders.filter((folder) => folder.baseline).slice(0, BATCH_SIZE);
    if (!pending.length) return true;
    const answers = await client.batch(pending.map((folder) => pageCall(folder.id, folder.link, folder.from, PAGE)));
    for (const [index, folder] of pending.entries()) {
      const page = readPage(answers[index]!, folder.link);
      if (page === "gone") folders.splice(folders.indexOf(folder), 1);
      else if (page === "lost") beginBaseline(folder, folder.from);
      else {
        folder.link = page.link;
        // As many as a filter ever returns: some may be missing, so the folder is read without one.
        if (isFull(folder, page, cap)) beginBaseline(folder, undefined);
        else if (page.done) delete folder.baseline;
      }
    }
  }
  return !folders.some((folder) => folder.baseline);
}

/** Has a folder's first round read (again) only for a place to go on from. */
export function beginBaseline(folder: FolderState, from: number | undefined): void {
  for (const key of ["link", "from", "given", "walk", "ready"] as const) delete folder[key];
  folder.baseline = true;
  if (from !== undefined) Object.assign(folder, { from, given: 0 });
}

/**
 * Counts what a filtered link has said, in its first round and the later ones, and returns whether that is as much as
 * one ever says: Microsoft only documents the number, so from there on it is taken to leave mail out.
 */
export function isFull(folder: FolderState, page: Page, cap: number): boolean {
  if (folder.from === undefined) return false;
  folder.given = (folder.given ?? 0) + page.entries.filter((entry) => !entry["@removed"]).length;
  return folder.given >= cap;
}
