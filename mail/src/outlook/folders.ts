/**
 * The mailbox's folders and what each means here. Folders are found by Graph's well-known names (inbox, sentitems, and so
 * on), never by what they are called, which follows the person's language. Every other folder takes the part of the one it
 * is in: a folder inside Deleted Items holds deleted mail, one inside Sync Issues holds none of the person's.
 *
 * Read whole each time, level by level (Graph lists one level a request), a batch for each: how often is sync's business.
 */
import { errorOf, GraphDataError, hasCode, isOk, pathOf, queryOf, type GraphAnswer, type GraphClient } from "./client.ts";
import { MicrosoftTokenError } from "./token.ts";

/**
 * What a folder's mail is: in the inbox (the Inbox itself, not a folder inside it), sent by the mailbox (Sent Items
 * itself), deleted, junk, or neither (the archive and the person's own folders).
 */
export type Role = "inbox" | "sent" | "trash" | "spam" | "other";

export interface FolderNode {
  id: string;
  /** Null for a folder that isn't synced: drafts, the outbox, and the system's own. */
  role: Role | null;
  /** One of Outlook's own folders, looked at on every visit. */
  main: boolean;
  /** How many items it holds, as Outlook counts them. */
  size: number;
  name: string;
  /** Directly in the mailbox, not inside another folder. */
  top: boolean;
}

export type FolderTree = ReadonlyMap<string, FolderNode>;

/** Outlook's own folders by their well-known names, with the part each plays; null leaves it and all inside it out. */
const WELL_KNOWN: Record<string, Role | null> = {
  inbox: "inbox",
  sentitems: "sent",
  archive: "other",
  junkemail: "spam",
  deleteditems: "trash",
  drafts: null,
  outbox: null,
  conversationhistory: null,
  syncissues: null,
};

export type WellKnown = "inbox" | "sentitems" | "archive" | "junkemail" | "deleteditems" | "drafts";

const FOLDER_FIELDS = "id,displayName,childFolderCount,totalItemCount";
const PAGE = 100;
/** What a folder made here for archived mail is called, when the mailbox has no archive of its own. */
const ARCHIVE_NAME = "Archive";

interface GraphFolder {
  "@odata.type"?: string;
  id?: string;
  displayName?: string;
  childFolderCount?: number;
  totalItemCount?: number;
}

interface FolderPage {
  value?: GraphFolder[];
  "@odata.nextLink"?: string;
}

export class FolderBook {
  readonly #client: GraphClient;
  /** The well-known folders' ids. They never change while the folder is there. */
  readonly #known = new Map<string, string>();
  /** Folders mail was found in that Outlook doesn't list (hidden ones), so each is looked for only once. */
  readonly #unlisted = new Set<string>();
  #tree: FolderTree | undefined;

  constructor(client: GraphClient) {
    this.#client = client;
  }

  /** The folders as last read, read first when they never were. */
  async tree(): Promise<FolderTree> {
    return this.#tree ?? this.read();
  }

  /** Reads every folder again. */
  read(): Promise<FolderTree> {
    this.#unlisted.clear();
    return this.#read();
  }

  async #read(): Promise<FolderTree> {
    const names = Object.keys(WELL_KNOWN).filter((name) => !this.#known.has(name));
    const [top, ...asked] = await this.#client.batch([
      { method: "GET", url: childrenUrl(null) },
      ...names.map((name) => ({ method: "GET" as const, url: `/me/mailFolders/${name}?$select=id` })),
    ]);
    names.forEach((name, index) => this.#learn(name, asked[index]!));
    const roles = new Map([...this.#known].map(([name, id]) => [id, WELL_KNOWN[name]!]));
    const tree = new Map<string, FolderNode>();
    let level = await this.#children(top!, null, true, roles, tree);
    while (level.length) {
      const answers = await this.#client.batch(level.map((folder) => ({ method: "GET", url: childrenUrl(folder.id) })));
      const next: FolderNode[] = [];
      for (const [index, folder] of level.entries()) next.push(...await this.#children(answers[index]!, folder, false, roles, tree));
      level = next;
    }
    if (!tree.size) throw new GraphDataError("Microsoft listed no folders for this mailbox.");
    // An archive the person removed: asked for by name again next time.
    for (const [name, id] of this.#known) if (!tree.has(id)) this.#known.delete(name);
    this.#tree = tree;
    return tree;
  }

  #learn(name: string, answer: GraphAnswer): void {
    const id = (answer.body as GraphFolder | undefined)?.id;
    if (isOk(answer) && typeof id === "string") this.#known.set(name, id);
    // A mailbox needn't have each of them: one never used isn't there.
    else if (answer.status !== 404) throw folderError(answer);
  }

  /** Takes one level's folders into `tree`, further pages included, and returns those with folders of their own. */
  async #children(
    first: GraphAnswer, parent: FolderNode | null, top: boolean, roles: ReadonlyMap<string, Role | null>, tree: Map<string, FolderNode>,
  ): Promise<FolderNode[]> {
    const deeper: FolderNode[] = [];
    let answer = first;
    for (;;) {
      // The folder went while the others were read.
      if (parent && answer.status === 404) return deeper;
      if (!isOk(answer)) throw folderError(answer);
      const page = answer.body as FolderPage | undefined;
      for (const folder of page?.value ?? []) {
        // A search folder shows mail that is in other folders.
        if (typeof folder.id !== "string" || tree.has(folder.id) || folder["@odata.type"]?.endsWith("mailSearchFolder")) continue;
        const own = roles.get(folder.id);
        // Inside Deleted Items or Junk Email even an archive is what those are: the person threw it away.
        const role = parent?.role === "trash" || parent?.role === "spam" ? parent.role : own === undefined ? "other" : own;
        const node: FolderNode = { id: folder.id, role, main: own !== undefined, size: folder.totalItemCount ?? 0, name: folder.displayName ?? "", top };
        tree.set(node.id, node);
        if (role !== null && (folder.childFolderCount ?? 0) > 0) deeper.push(node);
      }
      const next = page?.["@odata.nextLink"];
      if (!next) return deeper;
      answer = await this.#client.answer({ method: "GET", url: pathOf(next) });
    }
  }

  /** The part a folder plays, or null when it isn't synced. A folder made since the last reading is read first. */
  async roleOf(id: string): Promise<Role | null> {
    const known = (await this.tree()).get(id);
    if (known) return known.role;
    if (this.#unlisted.has(id)) return null;
    const found = (await this.#read()).get(id);
    if (!found) this.#unlisted.add(id);
    return found?.role ?? null;
  }

  /** One of Outlook's own folders, or undefined when this mailbox has none. */
  async id(name: WellKnown): Promise<string | undefined> {
    if (!this.#known.has(name)) this.#learn(name, await this.#client.answer({ method: "GET", url: `/me/mailFolders/${name}?$select=id` }));
    return this.#known.get(name);
  }

  /** Where archived mail goes: the mailbox's Archive folder, or one made for it when there is none. */
  async archive(): Promise<string> {
    const own = await this.id("archive");
    if (own) return own;
    const named = this.#named(await this.read());
    if (named) return named;
    const made = await this.#client.answer({ method: "POST", url: "/me/mailFolders", json: { displayName: ARCHIVE_NAME } });
    const id = (made.body as GraphFolder | undefined)?.id;
    if (isOk(made) && typeof id === "string") {
      this.#tree = undefined;
      return id;
    }
    // Made by someone else in the meantime.
    const since = hasCode(made, "ErrorFolderExists") ? this.#named(await this.read()) : undefined;
    if (since) return since;
    throw errorOf(made);
  }

  #named(tree: FolderTree): string | undefined {
    return [...tree.values()].find((folder) => folder.top && folder.role === "other" && folder.name.trim().toLowerCase() === ARCHIVE_NAME.toLowerCase())?.id;
  }
}

function childrenUrl(parent: string | null): string {
  const path = parent === null ? "/me/mailFolders" : `/me/mailFolders/${encodeURIComponent(parent)}/childFolders`;
  return path + queryOf({ $select: FOLDER_FIELDS, $top: PAGE });
}

/** The folders are the first thing asked for: a sign-in that lacks the mail scope shows here. */
export function folderError(answer: GraphAnswer): Error {
  if (answer.status === 403 && hasCode(answer, "ErrorAccessDenied")) {
    return new MicrosoftTokenError(
      "token_refused",
      "This sign-in doesn't let Usual Mail read the mailbox (Mail.ReadWrite). Sign in with Microsoft again and allow it.",
    );
  }
  return errorOf(answer);
}
