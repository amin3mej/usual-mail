/** Messages, folders and attachments as Graph shows them, with `$select`, `$filter` and `$orderby` as it documents them. */
import type { Email } from "postal-mime";
import { fileId, type FakeFolder, type FakeMailbox, type FakeMessage } from "./store.ts";

export type Json = Record<string, unknown>;

/** Graph shows whole seconds. */
export function time(ms: number): string {
  return `${new Date(ms).toISOString().slice(0, 19)}Z`;
}

type PostalAddress = NonNullable<Email["from"]>;

function recipient(address: PostalAddress | undefined): Json | undefined {
  return address?.address ? { emailAddress: { name: address.name || address.address, address: address.address } } : undefined;
}

function recipients(list: readonly PostalAddress[] | undefined): Json[] {
  return (list ?? [])
    .flatMap((entry) => entry.group ?? [entry])
    .map((entry) => recipient(entry as PostalAddress))
    .filter((entry): entry is Json => entry !== undefined);
}

export function textOf(message: FakeMessage): string {
  return message.email.text ?? (message.email.html ?? "").replace(/<[^>]*>/g, " ").replace(/\s+/g, " ").trim();
}

function isInline(attachment: Email["attachments"][number]): boolean {
  return Boolean(attachment.contentId && attachment.disposition !== "attachment");
}

/** Whether it has files or links to some; pictures shown in the text don't count, as Microsoft documents. */
export function hasFiles(message: FakeMessage): boolean {
  return message.links.length > 0 || message.email.attachments.some((attachment) => !isInline(attachment));
}

/** Every property, `internetMessageHeaders` too, which Graph gives only when it is selected. */
export function messageJson(message: FakeMessage, id: string): Json {
  const { email } = message;
  return {
    "@odata.etag": `W/"${message.isRead}${message.categories.join()}"`,
    id,
    createdDateTime: time(message.created),
    lastModifiedDateTime: time(message.modified),
    receivedDateTime: time(message.received),
    sentDateTime: time(message.sent),
    categories: [...message.categories],
    hasAttachments: hasFiles(message),
    internetMessageId: message.messageId,
    subject: email.subject ?? "",
    bodyPreview: textOf(message).slice(0, 255),
    importance: "normal",
    parentFolderId: message.folder,
    conversationId: message.conversationId,
    isRead: message.isRead,
    isDraft: message.isDraft,
    body: { contentType: email.html ? "html" : "text", content: email.html ?? email.text ?? "" },
    sender: recipient(email.sender ?? email.from),
    from: recipient(email.from),
    toRecipients: recipients(email.to),
    ccRecipients: recipients(email.cc),
    bccRecipients: recipients(email.bcc),
    replyTo: recipients(email.replyTo),
    internetMessageHeaders: email.headers.map(({ originalKey, key, value }) => ({ name: originalKey ?? key, value })),
  };
}

export function attachmentsJson(message: FakeMessage): Json[] {
  const files = message.email.attachments.map((attachment, index): Json => ({
    "@odata.type": attachment.mimeType === "message/rfc822" ? "#microsoft.graph.itemAttachment" : "#microsoft.graph.fileAttachment",
    id: fileId(message, index),
    name: attachment.filename ?? `file-${index}`,
    contentType: attachment.mimeType === "message/rfc822" ? null : attachment.mimeType,
    size: (attachment.content as ArrayBuffer).byteLength,
    isInline: isInline(attachment),
    ...(attachment.contentId && { contentId: attachment.contentId.replace(/^<|>$/g, "") }),
    contentBytes: "",
  }));
  const links = message.links.map((name, index): Json => ({
    "@odata.type": "#microsoft.graph.referenceAttachment",
    id: fileId(message, `link-${index}`),
    name,
    contentType: null,
    size: 0,
    isInline: false,
  }));
  return [...files, ...links];
}

export function folderJson(mailbox: FakeMailbox, folder: FakeFolder): Json {
  const inside = mailbox.in(folder.id);
  return {
    "@odata.type": folder.search ? "#microsoft.graph.mailSearchFolder" : "#microsoft.graph.mailFolder",
    id: folder.id,
    displayName: folder.name,
    parentFolderId: folder.parent ?? "AAAAroot=",
    childFolderCount: mailbox.children(folder.id).filter((child) => !child.hidden).length,
    unreadItemCount: inside.filter((message) => !message.isRead).length,
    totalItemCount: inside.length,
    isHidden: folder.hidden ?? false,
  };
}

/** Only the selected properties, the id always; type casts ("microsoft.graph.fileAttachment/contentId") too. */
export function select(object: Json, fields: string | undefined): Json {
  if (!fields) {
    const { internetMessageHeaders: _headers, ...rest } = object;
    return rest;
  }
  const names = new Set(["id", "@odata.etag", "@odata.type", ...fields.split(",").map((name) => name.trim().split("/").at(-1)!)]);
  return Object.fromEntries(Object.entries(object).filter(([name]) => names.has(name)));
}

export class QueryError extends Error {
  readonly status: number;
  readonly code: string;

  constructor(status: number, code: string, message = "The query isn't one this mailbox takes.") {
    super(message);
    this.status = status;
    this.code = code;
  }
}

const FILTERED: Record<string, (message: FakeMessage) => string | number | boolean> = {
  receivedDateTime: (message) => Math.floor(message.received / 1000),
  sentDateTime: (message) => Math.floor(message.sent / 1000),
  conversationId: (message) => message.conversationId,
  internetMessageId: (message) => message.messageId,
  parentFolderId: (message) => message.folder,
  isRead: (message) => message.isRead,
  isDraft: (message) => message.isDraft,
};

interface Condition {
  name: string;
  test(message: FakeMessage): boolean;
}

/** `name op value`, several joined by `and`: what this package asks for, and nothing Graph's pages don't show. */
export function conditions(filter: string | undefined): Condition[] {
  if (!filter) return [];
  return filter.split(/ and (?=\w+ (?:eq|ne|ge|gt|le|lt) )/).map((part) => {
    const [, name, operator, written] = /^(\w+) (eq|ne|ge|gt|le|lt) (.+)$/s.exec(part.trim()) ?? [];
    const read = name === undefined ? undefined : FILTERED[name];
    if (!read || written === undefined) throw new QueryError(400, "ErrorInvalidUrlQueryFilter");
    const value = valueOf(written);
    return { name: name!, test: (message) => compare(read(message), operator!, value) };
  });
}

function valueOf(written: string): string | number | boolean {
  const text = /^'((?:[^']|'')*)'$/s.exec(written);
  if (text) return text[1]!.replace(/''/g, "'");
  if (written === "true" || written === "false") return written === "true";
  const at = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z$/.test(written) ? Date.parse(written) : Number.NaN;
  if (Number.isNaN(at)) throw new QueryError(400, "ErrorInvalidUrlQueryFilter");
  return Math.floor(at / 1000);
}

function compare(left: string | number | boolean, operator: string, right: string | number | boolean): boolean {
  switch (operator) {
    case "eq": return left === right;
    case "ne": return left !== right;
    case "ge": return left >= right;
    case "gt": return left > right;
    case "le": return left <= right;
    default: return left < right;
  }
}

/** The messages a list query finds, in order. */
export function listMessages(messages: FakeMessage[], filter: string | undefined, orderBy: string | undefined): FakeMessage[] {
  const wanted = conditions(filter);
  if (orderBy !== undefined && orderBy !== "receivedDateTime desc" && orderBy !== "receivedDateTime") throw new QueryError(400, "ErrorInvalidUrlQuery");
  // Microsoft: what is sorted by must be filtered by too, before anything else.
  if (orderBy !== undefined && wanted.length && wanted[0]!.name !== "receivedDateTime") throw new QueryError(400, "InefficientFilter");
  const found = messages.filter((message) => wanted.every(({ test }) => test(message)));
  return orderBy === "receivedDateTime" ? found.reverse() : found;
}
