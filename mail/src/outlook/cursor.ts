/**
 * The Outlook sync cursor, opaque to the server: where each folder's list of changes has got to, how far a listing of
 * the window has got, and just enough to tell a message the server has from a new one.
 *
 * It is kept small, since it is written with nearly every sync: the folder ids' common beginning is stored once, a
 * folder's link without its address and without the folder's id, and a message as eight characters of its id's hash.
 */
import { createHash } from "node:crypto";
import type { Role } from "./folders.ts";

/** One folder's place. */
export interface FolderState {
  id: string;
  role: Role;
  /** One of Outlook's own folders: looked at on every visit, however many folders there are. */
  main?: true;
  /** The link to go on from, without Graph's address: the next page of a round, or the next round. Absent: not begun. */
  link?: string;
  /** Set while the first round is being read only to have a place to go on from: its messages come from the listing. */
  baseline?: true;
  /** `link` only follows mail received from this second on, and says at most 5,000 messages: `given` so far. */
  from?: number;
  given?: number;
  /** An unfiltered round read in the background, to replace such a link; `ready` once its end is reached. */
  walk?: string;
  ready?: true;
  /** It left Deleted Items or Junk Email with all its mail, which the server may never have stored: sent whole. */
  whole?: true;
  /**
   * The folder has another part now (`role` is the one it had), and another entry for that. This one is only read for
   * what left the folder, which nothing else tells: as many more rounds as this says, then the entry goes.
   */
  old?: number;
  /** Looked at since this tour of the folders began (`OutlookCursor.tour`). */
  toured?: true;
}

/** A listing of the window, newest first: the first sync's, or the one after a folder's place was lost. */
export interface Listing {
  /** After losing its place: known messages go as `changed`, and the first batch says `reset`. */
  again?: true;
  /** Nothing received before this second any more: the window was made smaller during the first sync. */
  from?: number;
  /** The second the last message listed was received in. */
  at?: number;
  /** The messages already listed that were received in that second (hashes). */
  same?: string;
  /** How many messages were sent, and how many there are to send as last counted; left out when they can't be. */
  sent: number;
  total?: number;
  /** Every folder's place is from this second or later: what changed since is looked at again (`OutlookCursor.check`). */
  placed: number;
  /** The boundary once this listing is done (`OutlookCursor.boundary`). */
  boundary: number;
}

/** A message to look at once more after a tour of the folders (check.ts). */
export interface Note {
  id: string;
  /** What the folder is that it was last reported from. */
  role: Role;
  /** Noted while a tour was under way, so it waits for the end of the next one. */
  during?: true;
}

export interface OutlookCursor {
  /** The first sync's window, as an ISO time: a listing after losing its place covers it again. */
  since?: string;
  /** Everything dated before this second was sent, so a change to it is `changed`. */
  boundary: number;
  /**
   * What `boundary` becomes after the next tour of the folders. One tour alone can miss a message: moved while it is
   * under way, from a folder still to be read to one read before.
   */
  next?: number;
  /** When the folders were last read, in seconds. */
  foldersAt: number;
  folders: FolderState[];
  listing?: Listing;
  /** The folders still to look at on this visit, by their position in `folders`. */
  due?: number[];
  /** When the tour of all folders under way began: it takes several calls, or several visits when there are many. */
  tour?: number;
  /** Messages still to look at: ids, with marks before them (`Mark`). */
  carried?: string[];
  /**
   * Messages reported from somewhere whose folder hasn't told of them itself, looked at once more after a tour of all
   * folders: a folder's list of changes says nothing of a message that came and went between two readings.
   */
  check?: Note[];
  /** Hashes of messages sent lately, whose date alone would make them look new; oldest first. */
  sent?: string;
  /** Hashes of messages lately reported removed, sent whole if they come back; oldest first. */
  removed?: string;
}

/** What may stand before an id in `carried`; no id begins with any of them. */
export const Mark = {
  /** To be sent whole. */
  whole: "!",
  /** Outlook didn't give it at the last visit. */
  tried: "?",
  /** Known only by the folder it left: the one it is in hasn't told of it. */
  elsewhere: "^",
} as const;

/** An id with its marks taken off. */
export function unmark(marked: string): { id: string; whole: boolean; tried: boolean; elsewhere: boolean } {
  const [marks] = /^[!?^]*/.exec(marked)!;
  return { id: marked.slice(marks.length), whole: marks.includes(Mark.whole), tried: marks.includes(Mark.tried), elsewhere: marks.includes(Mark.elsewhere) };
}

const PREFIX = "outlook1.";
/** Characters of a message id's hash: 48 bits, so two of a few hundred meet about once in a hundred billion messages. */
const HASH = 8;
const HASHES = /^(?:[A-Za-z0-9_-]{8})*$/;
const ROLES: Record<Role, string> = { inbox: "i", sent: "s", trash: "t", spam: "j", other: "o" };
const ROLE_OF = new Map(Object.entries(ROLES).map(([role, letter]) => [letter, role as Role]));
const DURING = "^";

export function hashOf(ref: string): string {
  return createHash("sha256").update(ref).digest("base64url").slice(0, HASH);
}

/** Whether a list of hashes holds one. */
export function holds(list: string | undefined, hash: string): boolean {
  for (let at = 0; list && at < list.length; at += HASH) if (list.startsWith(hash, at)) return true;
  return false;
}

/** The list with a hash put last, at most `most` long: the oldest go first. */
export function append(list: string | undefined, hash: string, most: number): string {
  const kept = holds(list, hash) ? without(list, hash) ?? "" : list ?? "";
  return (kept + hash).slice(-most * HASH);
}

export function without(list: string | undefined, hash: string): string | undefined {
  let out = "";
  for (let at = 0; list && at < list.length; at += HASH) if (!list.startsWith(hash, at)) out += list.slice(at, at + HASH);
  return out || undefined;
}

export function countOf(list: string | undefined): number {
  return (list?.length ?? 0) / HASH;
}

/** What is written: short names, since the folders repeat them. */
interface WireFolder {
  i: string;
  r: string;
  m?: 1;
  l?: string;
  b?: 1;
  f?: number;
  n?: number;
  w?: string;
  y?: 1;
  e?: 1;
  o?: number;
  u?: 1;
}

interface Wire {
  v: 1;
  s?: string;
  b: number;
  a?: number;
  g: number;
  p: string;
  f: WireFolder[];
  l?: { a?: 1; f?: number; p?: number; h?: string; n: number; t?: number; s: number; b: number };
  d?: number[];
  t?: number;
  c?: string[];
  n?: string[];
  k?: string;
  x?: string;
}

export function encodeOutlookCursor(cursor: OutlookCursor): string {
  const common = commonStart(cursor.folders.map((folder) => folder.id));
  const listing = cursor.listing;
  const wire: Wire = {
    v: 1,
    ...(cursor.since !== undefined && { s: cursor.since }),
    b: cursor.boundary,
    ...(cursor.next !== undefined && { a: cursor.next }),
    g: cursor.foldersAt,
    p: common,
    f: cursor.folders.map((folder) => ({
      i: folder.id.slice(common.length),
      r: ROLES[folder.role],
      ...(folder.main && { m: 1 as const }),
      ...(folder.link !== undefined && { l: shorten(folder.link, folder.id) }),
      ...(folder.baseline && { b: 1 as const }),
      ...(folder.from !== undefined && { f: folder.from }),
      ...(folder.given !== undefined && { n: folder.given }),
      ...(folder.walk !== undefined && { w: shorten(folder.walk, folder.id) }),
      ...(folder.ready && { y: 1 as const }),
      ...(folder.whole && { e: 1 as const }),
      ...(folder.old !== undefined && { o: folder.old }),
      ...(folder.toured && { u: 1 as const }),
    })),
    ...(listing && {
      l: {
        ...(listing.again && { a: 1 as const }),
        ...(listing.from !== undefined && { f: listing.from }),
        ...(listing.at !== undefined && { p: listing.at }),
        ...(listing.same && { h: listing.same }),
        n: listing.sent,
        ...(listing.total !== undefined && { t: listing.total }),
        s: listing.placed,
        b: listing.boundary,
      },
    }),
    ...(cursor.due?.length && { d: cursor.due }),
    ...(cursor.tour !== undefined && { t: cursor.tour }),
    ...(cursor.carried?.length && { c: cursor.carried }),
    ...(cursor.check?.length && { n: cursor.check.map(({ id, role, during }) => ROLES[role] + (during ? DURING : "") + id) }),
    ...(cursor.sent && { k: cursor.sent }),
    ...(cursor.removed && { x: cursor.removed }),
  };
  return PREFIX + JSON.stringify(wire);
}

export function decodeOutlookCursor(value: string): OutlookCursor {
  if (!value.startsWith(PREFIX)) throw new Error("This cursor doesn't belong to an Outlook inbox.");
  let data: unknown;
  try {
    data = JSON.parse(value.slice(PREFIX.length));
  } catch {
    throw new Error("The Outlook cursor is damaged.");
  }
  if (!isWire(data)) throw new Error("The Outlook cursor is damaged.");
  const wire = data;
  const listing = wire.l;
  return {
    ...(wire.s !== undefined && { since: wire.s }),
    boundary: wire.b,
    ...(wire.a !== undefined && { next: wire.a }),
    foldersAt: wire.g,
    folders: wire.f.map((folder) => {
      const id = wire.p + folder.i;
      return {
        id,
        role: ROLE_OF.get(folder.r)!,
        ...(folder.m && { main: true as const }),
        ...(folder.l !== undefined && { link: lengthen(folder.l, id) }),
        ...(folder.b && { baseline: true as const }),
        ...(folder.f !== undefined && { from: folder.f }),
        ...(folder.n !== undefined && { given: folder.n }),
        ...(folder.w !== undefined && { walk: lengthen(folder.w, id) }),
        ...(folder.y && { ready: true as const }),
        ...(folder.e && { whole: true as const }),
        ...(folder.o !== undefined && { old: folder.o }),
        ...(folder.u && { toured: true as const }),
      };
    }),
    ...(listing && {
      listing: {
        ...(listing.a && { again: true as const }),
        ...(listing.f !== undefined && { from: listing.f }),
        ...(listing.p !== undefined && { at: listing.p }),
        ...(listing.h && { same: listing.h }),
        sent: listing.n,
        ...(listing.t !== undefined && { total: listing.t }),
        placed: listing.s,
        boundary: listing.b,
      },
    }),
    ...(wire.d && { due: wire.d }),
    ...(wire.t !== undefined && { tour: wire.t }),
    ...(wire.c && { carried: wire.c }),
    ...(wire.n && { check: wire.n.map(readNote) }),
    ...(wire.k && { sent: wire.k }),
    ...(wire.x && { removed: wire.x }),
  };
}

function isWire(data: unknown): data is Wire {
  if (data === null || typeof data !== "object") return false;
  const wire = data as Partial<Wire>;
  if (wire.v !== 1 || !isTime(wire.b) || !isTime(wire.g) || typeof wire.p !== "string" || !Array.isArray(wire.f)) return false;
  if (wire.s !== undefined && (typeof wire.s !== "string" || Number.isNaN(Date.parse(wire.s)))) return false;
  if (!wire.f.every(isWireFolder)) return false;
  const count = wire.f.length;
  if (wire.d !== undefined && !(Array.isArray(wire.d) && wire.d.every((index) => isCount(index) && index < count))) return false;
  if (!isOptional(wire.t) || !isOptional(wire.a)) return false;
  if (!isIds(wire.c) || !isIds(wire.n) || wire.n?.some((note) => !ROLE_OF.has(note[0]!) || !readNote(note).id)) return false;
  if (!isHashes(wire.k) || !isHashes(wire.x)) return false;
  const listing = wire.l;
  if (listing === undefined) return true;
  return listing !== null && typeof listing === "object" && isFlag(listing.a) && isOptional(listing.f) && isOptional(listing.p) && isHashes(listing.h) &&
    isCount(listing.n) && (listing.t === undefined || isCount(listing.t)) && isTime(listing.s) && isTime(listing.b);
}

function isWireFolder(folder: unknown): folder is WireFolder {
  if (folder === null || typeof folder !== "object") return false;
  const f = folder as Partial<WireFolder>;
  return typeof f.i === "string" && typeof f.r === "string" && ROLE_OF.has(f.r) && [f.m, f.b, f.y, f.e, f.u].every(isFlag) &&
    isLink(f.l) && isLink(f.w) && isOptional(f.f) && [f.n, f.o].every((count) => count === undefined || isCount(count));
}

/** A noted message as it is written: its folder's letter, the sign when it was noted during a tour, and its id. */
function readNote(text: string): Note {
  const during = text[1] === DURING;
  return { id: text.slice(during ? 2 : 1), role: ROLE_OF.get(text[0]!)!, ...(during && { during: true as const }) };
}

function isTime(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value);
}

function isOptional(value: unknown): boolean {
  return value === undefined || isTime(value);
}

function isCount(value: unknown): value is number {
  return isTime(value) && value >= 0;
}

function isFlag(value: unknown): boolean {
  return value === undefined || value === 1;
}

function isIds(value: unknown): boolean {
  return value === undefined || (Array.isArray(value) && value.every((id) => typeof id === "string" && id.length > 0));
}

function isHashes(value: unknown): boolean {
  return value === undefined || (typeof value === "string" && HASHES.test(value));
}

/** A path under Graph's address, never an address: the access token goes only there. */
function isLink(value: unknown): boolean {
  return value === undefined || (typeof value === "string" && /^[*~]?\/[^/]/.test(value));
}

function commonStart(ids: readonly string[]): string {
  let common = ids[0] ?? "";
  for (const id of ids) {
    let same = 0;
    while (same < common.length && id[same] === common[same]) same++;
    common = common.slice(0, same);
  }
  return common;
}

/** How a link may write its folder's id, with the sign that stands for it. */
const FORMS: ReadonlyArray<[sign: string, form: (id: string) => string]> = [["*", (id) => id], ["~", encodeURIComponent]];

/** The link without the folder's id, when that can be undone exactly (links must be given back as they came): a sign first, and again where the id was. */
function shorten(link: string, id: string): string {
  for (const [sign, form] of FORMS) {
    const short = sign + link.replace(form(id), sign);
    if (short.length < link.length && lengthen(short, id) === link) return short;
  }
  return link;
}

function lengthen(link: string, id: string): string {
  const form = FORMS.find(([sign]) => link.startsWith(sign));
  return form ? link.slice(1).replace(form[0], () => form[1](id)) : link;
}
