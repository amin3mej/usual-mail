/**
 * What `apply` asks of messages in one IMAP folder: their `\Seen` flag, or another folder with a stack's keyword.
 * However many are named, each step is one command, and what became of each message is told by its UID. A message that
 * isn't there any more says so and the others go on; an error stands for all of them.
 */
import type { ImapFlow } from "imapflow";
import { STACKS, type ProviderOpResult, type Stack } from "@usualmail/core";
import type { ImapConnection } from "./connection.ts";
import { hasFlag } from "./convert.ts";
import { decodeRef, encodeRef } from "./cursor.ts";
import { allowsKeywords, uidSearch } from "./scan.ts";
import { encodeUids } from "./uidset.ts";
import { keywordFor, type Names } from "../names.ts";

export const NO_KEYWORDS_NOTE = "This IMAP folder can't keep custom keywords, so the stack is kept only in Usual Mail.";
const STALE = "The message is no longer where Usual Mail last saw it. Sync again.";

/** Messages of one folder, by their UIDs. */
export interface Messages {
  path: string;
  uidValidity: string;
  uids: readonly number[];
}

/** What became of each message, by its UID before. */
export type Outcomes = Map<number, ProviderOpResult>;

export async function flagSeen(connection: ImapConnection, from: Messages, seen: boolean): Promise<Outcomes> {
  const there = await inFolder(connection, from, async (client, uids) => {
    if (seen) await client.messageFlagsAdd(encodeUids(uids), ["\\Seen"], { uid: true });
    else await client.messageFlagsRemove(encodeUids(uids), ["\\Seen"], { uid: true });
    return uids;
  });
  return outcomesOf(from, there ?? [], (uid) => stayed(from, uid));
}

export async function moveTo(connection: ImapConnection, from: Messages, target: string): Promise<Outcomes> {
  const moved = await inFolder(connection, from, (client, uids) => moveSelected(client, uids, target));
  const refs = await newRefs(connection, target, moved);
  return outcomesOf(from, moved?.uids ?? [], (uid) => went(refs.get(uid)));
}

/**
 * Puts messages in `target` with `stack` (or none). The keywords are set where the messages are, when that
 * folder allows them, so they travel with the move. When a stack is wanted somewhere else, the target is
 * checked too and the keyword set there, since a server may drop keywords on a move or the source may not
 * have taken them. Where the target can't keep keywords, the result says so in `note`.
 */
export async function placeIn(connection: ImapConnection, from: Messages, target: string, stack: Stack | undefined, names: Names): Promise<Outcomes> {
  const here = await inFolder(connection, from, async (client, uids) => {
    const allowed = Boolean(client.mailbox && allowsKeywords(client.mailbox, names));
    if (allowed) await setStackKeywords(client, uids, stack, names);
    return { uids, allowed, moved: target === from.path ? undefined : await moveSelected(client, uids, target) };
  });
  if (!here?.moved) return outcomesOf(from, here?.uids ?? [], (uid) => stayed(from, uid, stack && !here!.allowed ? NO_KEYWORDS_NOTE : undefined));

  const refs = await newRefs(connection, target, here.moved);
  if (!stack) return outcomesOf(from, here.uids, (uid) => went(refs.get(uid)));
  const allowed = await connection.withMailbox(target, async (client, mailbox) => {
    if (!allowsKeywords(mailbox, names)) return false;
    const uids = [...refs.values()].flatMap((ref) => decodeRef(ref)?.uid ?? []);
    if (uids.length) await setStackKeywords(client, uids, stack, names);
    return true;
  });
  return outcomesOf(from, here.uids, (uid) => {
    const ref = refs.get(uid);
    return went(ref, allowed && (ref || here.allowed) ? undefined : NO_KEYWORDS_NOTE);
  });
}

/** The answer for each message asked about: the same for every one that was there, or its own by its UID. */
function outcomesOf(from: Messages, there: readonly number[], result: (uid: number) => ProviderOpResult): Outcomes {
  const found = new Set(there);
  return new Map(from.uids.map((uid) => [uid, found.has(uid) ? result(uid) : { ok: false, error: STALE }]));
}

/** A message that stayed where it is, under the ref it had. */
export function stayed({ path, uidValidity }: Messages, uid: number, note?: string): ProviderOpResult {
  return { ok: true, ref: encodeRef({ path, uidValidity, uid }), ...(note && { note }) };
}

/** A message moved, under its new ref where that is known. */
function went(ref: string | undefined, note?: string): ProviderOpResult {
  return { ok: true, ...(ref && { ref }), ...(note && { note }) };
}

/** Puts the stack's keyword on and the other one off, sending only what differs. The folder is selected. */
async function setStackKeywords(client: ImapFlow, uids: readonly number[], stack: Stack | undefined, names: Names): Promise<void> {
  const flags = new Map<number, Set<string>>();
  for await (const item of client.fetch(encodeUids(uids), { uid: true, flags: true }, { uid: true })) flags.set(item.uid, item.flags ?? new Set());
  for (const each of STACKS) {
    const keyword = keywordFor(names[each]);
    const having = uids.filter((uid) => hasFlag(flags.get(uid) ?? new Set(), keyword));
    if (each !== stack) {
      if (having.length) await client.messageFlagsRemove(encodeUids(having), [keyword], { uid: true });
    } else if (having.length < uids.length) {
      await client.messageFlagsAdd(encodeUids(uids.filter((uid) => !having.includes(uid))), [keyword], { uid: true });
    }
  }
}

interface Moved {
  /** The messages moved, by their UIDs before. */
  uids: number[];
  /** Their UIDs now, when the server says them (UIDPLUS). */
  now?: { uidValidity: string; uids: ReadonlyMap<number, number> };
  messageIds: Map<number, string>;
  /** The target's next UID before the move. */
  uidNextBefore?: number;
}

/** Moves messages out of the selected folder. */
async function moveSelected(client: ImapFlow, uids: readonly number[], target: string): Promise<Moved> {
  const messageIds = new Map<number, string>();
  for await (const item of client.fetch(encodeUids(uids), { uid: true, envelope: true }, { uid: true })) {
    if (item.envelope?.messageId) messageIds.set(item.uid, item.envelope.messageId);
  }
  const status = await client.status(target, { uidNext: true });
  const result = await client.messageMove(encodeUids(uids), target, { uid: true });
  if (!result) throw new Error(`The server refused to move the message to ${target}.`);
  const moved: Moved = { uids: [...uids], messageIds };
  if (result.uidMap?.size && result.uidValidity !== undefined) moved.now = { uidValidity: result.uidValidity.toString(), uids: result.uidMap };
  if (status && status.uidNext !== undefined) moved.uidNextBefore = status.uidNext;
  return moved;
}

/** The moved messages' new refs, by their UIDs before: from COPYUID, else by Message-ID among the target's new UIDs. */
async function newRefs(connection: ImapConnection, target: string, moved: Moved | undefined): Promise<Map<number, string>> {
  const refs = new Map<number, string>();
  if (!moved) return refs;
  const unsaid: number[] = [];
  for (const uid of moved.uids) {
    const now = moved.now?.uids.get(uid);
    if (now) refs.set(uid, encodeRef({ path: target, uidValidity: moved.now!.uidValidity, uid: now }));
    else unsaid.push(uid);
  }
  if (!unsaid.length) return refs;
  const from = moved.uidNextBefore ?? 1;
  await connection.withMailbox(target, async (client, mailbox) => {
    /** Copies of one mail share a Message-ID: the newest of them are these, in the order they were in. */
    const taken = new Set<number>();
    for (const uid of unsaid.sort((a, b) => b - a)) {
      const messageId = moved.messageIds.get(uid);
      const query = messageId ? { uid: `${from}:*`, header: { "message-id": messageId } } : { uid: `${from}:*` };
      const found = (await uidSearch(client, query)).filter((there) => there >= from && !taken.has(there)).sort((a, b) => a - b);
      const now = messageId || (found.length === 1 && unsaid.length === 1) ? found.at(-1) : undefined;
      if (now === undefined) continue;
      taken.add(now);
      refs.set(uid, encodeRef({ path: target, uidValidity: mailbox.uidValidity.toString(), uid: now }));
    }
  });
  return refs;
}

/**
 * Selects the folder, checks it is still the same one, and runs `work` with the messages still in it; undefined when
 * none is.
 */
async function inFolder<T>(connection: ImapConnection, { path, uidValidity, uids }: Messages, work: (client: ImapFlow, uids: number[]) => Promise<T>): Promise<T | undefined> {
  return connection.withMailbox(path, async (client, mailbox) => {
    if (mailbox.uidValidity.toString() !== uidValidity) return undefined;
    const there = new Set(await uidSearch(client, { uid: encodeUids(uids) }));
    const found = uids.filter((uid) => there.has(uid));
    return found.length ? work(client, found) : undefined;
  }, false);
}
