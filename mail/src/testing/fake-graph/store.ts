/**
 * The mailbox behind FakeGraph: folders, messages, and a log of what changed in each folder, which the delta query
 * reads. Its methods are what another mail app, a rule or the mailbox itself would do, behind the provider's back.
 */
import { createHash, randomBytes } from "node:crypto";
import PostalMime, { type Email } from "postal-mime";

export interface FakeFolder {
  id: string;
  name: string;
  /** The folder it is in, or null for one directly in the mailbox. */
  parent: string | null;
  /** Graph's well-known name for one of Outlook's own folders. */
  known?: string;
  hidden?: boolean;
  /** A search folder: Graph lists it, but it holds no mail of its own. */
  search?: boolean;
}

export interface FakeFile {
  name: string;
  type: string;
  bytes: Uint8Array;
  inline?: boolean;
  contentId?: string;
}

export interface FakeMessage {
  /** The immutable id: stays when the message moves. */
  id: string;
  /** What Graph calls it when immutable ids aren't asked for: another after every move. */
  movingId: string;
  folder: string;
  mime: Buffer;
  email: Email;
  /** With angle brackets, as Graph gives it. */
  messageId: string;
  conversationId: string;
  isRead: boolean;
  isDraft: boolean;
  categories: string[];
  /** Milliseconds; Graph shows whole seconds and sorts by more. */
  received: number;
  created: number;
  sent: number;
  /** When it was last changed: a move is one, as in Microsoft's example of a move. */
  modified: number;
  /** The order messages came in, where their times are the same. */
  order: number;
  /** Links to files kept elsewhere, which have no bytes. */
  links: string[];
}

/** `in` and `out` of a folder, or a property that changed while it was there. */
export interface FolderChange {
  seq: number;
  id: string;
  kind: "in" | "out" | "isRead" | "categories";
}

export interface NewMessage {
  folder: string;
  received?: number;
  created?: number;
  isRead?: boolean;
  isDraft?: boolean;
  categories?: string[];
  conversationId?: string;
  links?: string[];
}

/** Outlook's own folders, with the names an English mailbox gives them. */
const OWN: ReadonlyArray<[known: string, name: string, parent?: string]> = [
  ["inbox", "Inbox"], ["drafts", "Drafts"], ["sentitems", "Sent Items"], ["deleteditems", "Deleted Items"], ["junkemail", "Junk Email"],
  ["archive", "Archive"], ["outbox", "Outbox"], ["conversationhistory", "Conversation History"], ["syncissues", "Sync Issues"],
  ["conflicts", "Conflicts", "syncissues"],
];

export class FakeMailbox {
  readonly folders = new Map<string, FakeFolder>();
  readonly messages = new Map<string, FakeMessage>();
  readonly #logs = new Map<string, FolderChange[]>();
  readonly #now: () => number;
  /** Goes up with every change. */
  seq = 0;

  constructor(now: () => number, names: Partial<Record<string, string | null>> = {}) {
    this.#now = now;
    for (const [known, name, parent] of OWN) {
      const own = names[known];
      if (own !== null) this.addFolder(own ?? name, parent && this.known(parent).id, { known });
    }
  }

  /** One of Outlook's own folders. */
  known(name: string): FakeFolder {
    const folder = [...this.folders.values()].find((f) => f.known === name);
    if (!folder) throw new Error(`The fake mailbox has no ${name}`);
    return folder;
  }

  /** A folder by its id, its well-known name or what it is called. */
  folder(name: string): FakeFolder {
    const all = [...this.folders.values()];
    const folder = this.folders.get(name) ?? all.find((f) => f.known === name) ?? all.find((f) => f.name === name);
    if (!folder) throw new Error(`The fake mailbox has no folder ${name}`);
    return folder;
  }

  addFolder(name: string, parent: string | null = null, more: Pick<FakeFolder, "known" | "hidden" | "search"> = {}): FakeFolder {
    // Ids of one mailbox's folders begin alike, and hold characters a path has to encode.
    const folder: FakeFolder = { id: `AQMkAGFrZS1tYWlsYm94LjQ/AAA${randomBytes(9).toString("base64")}+AA=`, name, parent, ...more };
    this.folders.set(folder.id, folder);
    return folder;
  }

  children(parent: string | null): FakeFolder[] {
    return [...this.folders.values()].filter((folder) => folder.parent === parent);
  }

  /** Deletes a folder for good, with everything in it. */
  deleteFolder(id: string): void {
    for (const child of this.children(id)) this.deleteFolder(child.id);
    for (const message of this.in(id)) this.messages.delete(message.id);
    this.folders.delete(id);
    this.#logs.delete(id);
  }

  /** The messages in a folder, newest first. */
  in(folder: string): FakeMessage[] {
    return newestFirst([...this.messages.values()].filter((message) => message.folder === folder));
  }

  all(): FakeMessage[] {
    return newestFirst([...this.messages.values()]);
  }

  /** By either of its ids. */
  find(id: string): FakeMessage | undefined {
    return this.messages.get(id) ?? [...this.messages.values()].find((message) => message.movingId === id);
  }

  findByMessageId(messageId: string): FakeMessage | undefined {
    return [...this.messages.values()].find((message) => message.messageId === `<${messageId}>`);
  }

  async add(mime: Uint8Array, message: NewMessage): Promise<FakeMessage> {
    const email = await parse(mime);
    const at = this.#now();
    const messageId = email.messageId || `<${randomBytes(12).toString("hex")}@outlook.example>`;
    const added: FakeMessage = {
      id: `AAkALgAAAAAA/${randomBytes(24).toString("base64")}+Q==`,
      movingId: movingId(),
      folder: message.folder,
      mime: Buffer.from(mime),
      email,
      messageId,
      conversationId: message.conversationId ?? this.#conversation(email),
      isRead: message.isRead ?? false,
      isDraft: message.isDraft ?? false,
      categories: [...(message.categories ?? [])],
      received: message.received ?? at,
      created: message.created ?? at,
      sent: Date.parse(email.date ?? "") || at,
      modified: message.created ?? at,
      order: ++this.seq,
      links: message.links ?? [],
    };
    this.messages.set(added.id, added);
    this.#log(added.folder, added.id, "in");
    return added;
  }

  move(message: FakeMessage, folder: string): void {
    if (message.folder === folder) return;
    this.#log(message.folder, message.id, "out");
    message.folder = folder;
    message.modified = this.#now();
    message.movingId = movingId();
    this.#log(folder, message.id, "in");
  }

  remove(message: FakeMessage): void {
    if (this.messages.delete(message.id)) this.#log(message.folder, message.id, "out");
  }

  /** Takes a message out of its folder without it being anywhere else yet: a draft on its way. */
  takeOut(message: FakeMessage): void {
    this.remove(message);
  }

  /** Puts a message taken out into a folder, under the ids it had. */
  putBack(message: FakeMessage, folder: string): void {
    message.folder = folder;
    message.order = ++this.seq;
    this.messages.set(message.id, message);
    this.#log(folder, message.id, "in");
  }

  setRead(message: FakeMessage, isRead: boolean): void {
    if (message.isRead === isRead) return;
    message.isRead = isRead;
    message.modified = this.#now();
    this.#log(message.folder, message.id, "isRead");
  }

  setCategories(message: FakeMessage, categories: readonly string[]): void {
    message.categories = [...categories];
    message.modified = this.#now();
    this.#log(message.folder, message.id, "categories");
  }

  /** What changed in a folder after `after`, up to `until`. */
  changes(folder: string, after: number, until: number): FolderChange[] {
    return (this.#logs.get(folder) ?? []).filter(({ seq }) => seq > after && seq <= until);
  }

  #log(folder: string, id: string, kind: FolderChange["kind"]): void {
    const log = this.#logs.get(folder) ?? [];
    log.push({ seq: ++this.seq, id, kind });
    this.#logs.set(folder, log);
  }

  /** Mail that answers mail of the mailbox joins its conversation; anything else begins one. */
  #conversation(email: Email): string {
    const named = `${email.inReplyTo ?? ""} ${email.references ?? ""}`;
    const parent = [...this.messages.values()].find((message) => named.includes(message.messageId));
    return parent?.conversationId ?? newConversation();
  }
}

export function newConversation(): string {
  return `AAQkAGFrZS1j${randomBytes(12).toString("base64")}=`;
}

function movingId(): string {
  return `AAMkAG${randomBytes(18).toString("base64url")}AAA=`;
}

export function parse(mime: Uint8Array): Promise<Email> {
  return PostalMime.parse(mime, { attachmentEncoding: "arraybuffer" });
}

function newestFirst(messages: FakeMessage[]): FakeMessage[] {
  return messages.sort((a, b) => b.received - a.received || b.order - a.order);
}

/** A stable id for the nth file of a message. */
export function fileId(message: FakeMessage, index: number | string): string {
  return `AAMkFile/${createHash("sha256").update(`${message.id} ${index}`).digest("base64").slice(0, 20)}=`;
}

/** The MIME with a file added to it, as a part of its own beside what was there. */
export function withFile(mime: Buffer, file: FakeFile): Buffer {
  const end = mime.indexOf("\r\n\r\n");
  const head = mime.subarray(0, end).toString("latin1").replace(/\r\n[ \t]+/g, " ").split("\r\n");
  const content = head.filter((line) => /^content-/i.test(line));
  const boundary = `fake-${randomBytes(12).toString("hex")}`;
  const name = `=?utf-8?B?${Buffer.from(file.name).toString("base64")}?=`;
  const part = [
    `--${boundary}`,
    `Content-Type: ${file.type}; name="${name}"`,
    "Content-Transfer-Encoding: base64",
    `Content-Disposition: ${file.inline ? "inline" : "attachment"}; filename="${name}"`,
    ...(file.contentId ? [`Content-ID: <${file.contentId}>`] : []),
    "",
    Buffer.from(file.bytes).toString("base64").replace(/.{76}/g, "$&\r\n"),
    `--${boundary}--`,
    "",
  ].join("\r\n");
  const kept = head.filter((line) => !/^content-/i.test(line));
  const top = [...kept, `Content-Type: multipart/mixed; boundary="${boundary}"`, "", `--${boundary}`, ...content, "", ""].join("\r\n");
  return Buffer.concat([Buffer.from(top, "latin1"), mime.subarray(end + 4), Buffer.from(`\r\n${part}`, "latin1")]);
}

/** The MIME with a header set to a value, in place of any it had. */
export function withHeader(mime: Buffer, name: string, value: string): Buffer {
  const end = mime.indexOf("\r\n\r\n");
  const head = mime.subarray(0, end).toString("latin1").replace(/\r\n(?=[ \t])/g, "\u0000").split("\r\n")
    .filter((line) => !line.toLowerCase().startsWith(`${name.toLowerCase()}:`)).map((line) => line.replace(/\u0000/g, "\r\n"));
  return Buffer.concat([Buffer.from([...head, `${name}: ${value}`].join("\r\n"), "latin1"), mime.subarray(end)]);
}
