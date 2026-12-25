/**
 * Writing Usual Mail's changes back to an IMAP mailbox. A message lives in one folder, so placement is a move:
 * screened is the Screening folder (which keeps no category: the server keeps it), else a filed category is its
 * folder under "Usual Mail/", else in the inbox is INBOX and out of it the archive folder. Stacks are keywords.
 * `untrash` is a placement out of the trash. A move returns the message's new ref.
 *
 * Messages of one folder that change alike go together, a hundred in a command (move.ts), so a thousand mails take
 * some dozens of commands rather than thousands.
 */
import type { ProviderOp, ProviderOpResult } from "@usualmail/core";
import type { ImapConnection } from "./connection.ts";
import { decodeRef, type FolderRole, type MessageLocation } from "./cursor.ts";
import { CREATE_NAMES, createFolder, discoverFolders, type FolderMap } from "./folders.ts";
import { groupsBy, stretches, type Asked } from "../groups.ts";
import { flagSeen, moveTo, placeIn, stayed, type Outcomes } from "./move.ts";
import type { OwnMoves } from "./own-moves.ts";
import { FILINGS, IN_INBOX_ONLY_UNFILED, type Names } from "../names.ts";

/** How many messages one command names: a line every server takes, and an answer well before the socket's timeout. */
const TOGETHER = 100;

/** An op on a message of this mailbox, with where the message is. */
type Located = Asked & { location: MessageLocation };

/**
 * Applies the ops, each message's own in their order. A move that gives a message a new ref is noted in `own`, so sync
 * needn't fetch it again, except a move out of the junk folder: a message that leaves spam is always sent whole, since
 * the server ignored it while it was there (docs/contract.md, "Providers").
 */
export async function applyImap(connection: ImapConnection, ops: ProviderOp[], names: Names, own?: OwnMoves, sentFolder?: string): Promise<ProviderOpResult[]> {
  const folders = new Folders(connection, names, sentFolder);
  const results = new Array<ProviderOpResult>(ops.length);
  const finish = async ({ op, at }: Asked, result: ProviderOpResult) => {
    if (result.ok && result.ref && result.ref !== op.ref && own && !(await folders.isJunk(op.ref))) own.moved(op.ref, result.ref);
    results[at] = result;
  };
  /** Set once the server can't be reached: nothing else would go through, and each try waits long. */
  let unreachable: string | undefined;

  const run = async (group: readonly Located[]): Promise<void> => {
    if (unreachable !== undefined) {
      for (const one of group) await finish(one, { ok: false, error: unreachable });
      return;
    }
    let outcomes: Outcomes;
    try {
      outcomes = await applyGroup(connection, folders, group, names);
    } catch (error) {
      unreachable = await connection.client().then(() => undefined, describe);
      // One of them may be what was refused: alone, the others go through.
      if (group.length > 1) for (const one of group) await run([one]);
      else await finish(group[0]!, { ok: false, error: describe(error) });
      return;
    }
    for (const one of group) {
      const outcome = outcomes.get(one.location.uid);
      if (outcome) await finish(one, outcome);
      // A move that broke off didn't reach it.
      else await run([one]);
    }
  };

  for (const stretch of stretches(ops)) {
    const located: Located[] = [];
    for (const { op, at } of stretch) {
      const location = decodeRef(op.ref);
      const wrong = location ? impossible(op) : "This isn't a ref from this IMAP mailbox.";
      if (location && !wrong) located.push({ op, at, location });
      else results[at] = { ok: false, error: wrong! };
    }
    for (const group of groupsBy(located, alike, TOGETHER)) await run(group);
  }
  return results;
}

/**
 * A message lives in one folder: the inbox or a category's or Screening's folder, never both (docs/contract-sync.md,
 * "Providers").
 */
function impossible(op: ProviderOp): string | undefined {
  return (op.op === "place" || op.op === "untrash") && op.inInbox && (op.category !== null || op.screened) ? IN_INBOX_ONLY_UNFILED : undefined;
}

/** What two messages must share to go in one command: the folder they are in and what is asked of them. */
function alike({ op, location }: Located): string {
  const asked = op.op === "seen" ? [op.op, op.seen] : op.op === "trash" ? [op.op] : ["place", roleOf(op), op.stack ?? null];
  return JSON.stringify([location.path, location.uidValidity, ...asked]);
}

/** Where a placed message goes: "place", and "untrash", which is a placement out of the trash. */
function roleOf(op: Extract<ProviderOp, { op: "place" | "untrash" }>): FolderRole {
  return op.screened ? "screening" : op.category ?? (op.inInbox ? "inbox" : "archive");
}

/** Applies ops that are `alike`; what became of each message, by its UID. */
async function applyGroup(connection: ImapConnection, folders: Folders, group: readonly Located[], names: Names): Promise<Outcomes> {
  const { op, location: { path, uidValidity } } = group[0]!;
  const from = { path, uidValidity, uids: group.map(({ location }) => location.uid) };
  if (op.op === "seen") return flagSeen(connection, from, op.seen);
  if (op.op === "trash") {
    // In the trash already: nothing to do, whatever the message is.
    if (await folders.find("trash") === path) return new Map(from.uids.map((uid) => [uid, stayed(from, uid)]));
    return moveTo(connection, from, await folders.ensure("trash"));
  }
  const role = roleOf(op);
  return placeIn(connection, from, role === "inbox" ? "INBOX" : await folders.ensure(role), op.stack, names);
}

/** The mailbox's folders by what they hold, listed once and again after one is made. */
class Folders {
  readonly #connection: ImapConnection;
  readonly #names: Names;
  readonly #sentFolder: string | undefined;
  #map: FolderMap | undefined;

  constructor(connection: ImapConnection, names: Names, sentFolder: string | undefined) {
    this.#connection = connection;
    this.#names = names;
    this.#sentFolder = sentFolder;
  }

  async find(role: FolderRole): Promise<string | undefined> {
    this.#map ??= await this.#connection.run((client) => discoverFolders(client, this.#names, this.#sentFolder));
    return this.#map.byRole[role];
  }

  /** The folder's path, made when there is none. */
  async ensure(role: FolderRole): Promise<string> {
    const existing = await this.find(role);
    if (existing) return existing;
    const name = (FILINGS as readonly string[]).includes(role) ? this.#names[role as keyof Names] : CREATE_NAMES[role];
    if (!name) throw new Error(`This mailbox has no ${role} folder.`);
    const path = await this.#connection.run((client) => createFolder(client, name));
    this.#map = undefined;
    return path;
  }

  /** Whether the ref is in the junk folder. When the folders can't be listed, it says yes: a download too many is harmless. */
  async isJunk(ref: string): Promise<boolean> {
    try {
      const junk = await this.find("junk");
      return junk !== undefined && decodeRef(ref)?.path === junk;
    } catch {
      return true;
    }
  }
}

function describe(error: unknown): string {
  const e = error as { mailboxMissing?: boolean; responseText?: string; message?: string };
  if (e?.mailboxMissing) return "The message's folder no longer exists. Sync again.";
  return e?.responseText || e?.message || String(error);
}
