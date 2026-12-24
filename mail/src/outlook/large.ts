/**
 * A message whose MIME is too large to hold, or that Outlook can't write out as MIME, read from Graph's own fields: the
 * headers the rules read, its text, and the list of its files without their bytes. It still goes through the package's
 * parser, so its HTML is cleaned and its headers are read as every other message's are.
 *
 * A failure that would come back with every try never fails the batch (the server would try the same cursor for ever and
 * the inbox would stop): what Outlook won't give is left out and the message's text says so. One that may pass does fail
 * it, since what is left out of a stored message stays out.
 */
import type { Address, ProviderAttachment } from "@usualmail/core";
import { cleanFilename, parseOrNote, unreadable, type ParseContext, type ParsedMessage } from "../message/parse.ts";
import { errorOf, GraphDataError, isOk, messageUrl, pathOf, queryOf, readUpTo, refusalOf, type GraphClient } from "./client.ts";

/** What a message says when its text is over the limit too. */
export const TEXT_LEFT_OUT = "This message's text is too large to keep here. Open it in Outlook to read it.";
/** The same when Outlook didn't give the text or the list of files, not because of their size. */
export const TEXT_NOT_GIVEN = "Outlook didn't give this message whole. Open it in Outlook to read it.";

const FIELDS = "id,subject,from,sender,toRecipients,ccRecipients,bccRecipients,replyTo,sentDateTime,receivedDateTime,internetMessageId";
/** Headers with no field of their own that the parser reads (message/headers.ts). */
const HEADERS = new Set([
  "in-reply-to", "references", "list-id", "list-unsubscribe", "list-unsubscribe-post", "list-post", "list-help", "list-owner", "precedence",
  "auto-submitted", "return-path", "x-autoreply", "x-autorespond", "feedback-id",
]);
/** Marks an attachment id that names Graph's own attachment, not a position in the MIME. */
const FILE = "g.";

interface Recipient {
  emailAddress?: { name?: string | null; address?: string | null };
}

interface JsonMessage {
  subject?: string | null;
  from?: Recipient | null;
  sender?: Recipient | null;
  toRecipients?: Recipient[];
  ccRecipients?: Recipient[];
  bccRecipients?: Recipient[];
  replyTo?: Recipient[];
  sentDateTime?: string;
  internetMessageId?: string | null;
  internetMessageHeaders?: Array<{ name?: string; value?: string }>;
  body?: { contentType?: string; content?: string };
}

interface JsonAttachment {
  "@odata.type"?: string;
  id?: string;
  name?: string | null;
  contentType?: string | null;
  size?: number;
  isInline?: boolean;
  contentId?: string | null;
}

/** Graph's id for the attachment an id from here names, or undefined for one that is a position in the MIME. */
export function fileOf(attachmentId: string): string | undefined {
  return attachmentId.startsWith(FILE) ? attachmentId.slice(FILE.length) || undefined : undefined;
}

/** The message from its fields, or undefined when Outlook no longer has it. */
export async function readFromFields(client: GraphClient, id: string, limit: number, parse: ParseContext): Promise<ParsedMessage | undefined> {
  const whole = await insist(client, id, () => readWhole(client, id, limit));
  if (whole === "gone") return undefined;
  const files = await insist(client, id, () => listFiles(client, id));
  if (files === "gone") return undefined;
  const isRefused = whole instanceof Error || files instanceof Error;
  const missing = isRefused ? TEXT_NOT_GIVEN : whole === "large" ? TEXT_LEFT_OUT : undefined;
  const message = whole === "large" || whole instanceof Error ? await insist(client, id, () => readNames(client, id)) : whole;
  if (message === "gone") return undefined;
  if (message instanceof Error) return unreadable(message, parse, id);
  const parsed = await fromFields(message, missing, parse, id);
  return { ...parsed, attachments: files instanceof Error ? [] : files };
}

/** A part of the message as Outlook gives it, `gone` when it no longer has the message, or why it refuses. */
type Given<T> = T | "gone" | Error;

/**
 * Asks for a part of the message, and when Outlook refuses, once more after it was asked, until it answers, for the
 * message's id alone. So only a refusal that comes while Outlook answers otherwise is taken for one: a few bad seconds
 * are waited out, and longer trouble fails the batch.
 */
async function insist<T>(client: GraphClient, id: string, ask: () => Promise<Given<T>>): Promise<Given<T>> {
  const first = await ask();
  if (!(first instanceof Error)) return first;
  const there = await client.answer({ method: "GET", url: messageUrl(id) + queryOf({ $select: "id" }) });
  if (there.status >= 500) throw errorOf(there);
  return !isOk(there) && refusalOf(there) === "gone" ? "gone" : ask();
}

/** The message with its headers and its text, or `large` when that is over the limit. */
async function readWhole(client: GraphClient, id: string, limit: number): Promise<Given<JsonMessage | "large">> {
  const url = messageUrl(id) + queryOf({ $select: `${FIELDS},internetMessageHeaders,body` });
  const answer = await client.read({ method: "GET", url, slow: true, otherWay: true }, (response) => readUpTo(response, limit));
  if ("failed" in answer) return refusalOf(answer.failed);
  if (answer.value === "large") return "large";
  return jsonOf(answer.value) ?? new GraphDataError("Microsoft gave an answer that can't be read.");
}

/** Only what names it: who wrote it to whom, when and what about. Nothing of this can be too large. */
async function readNames(client: GraphClient, id: string): Promise<Given<JsonMessage>> {
  const answer = await client.answer({ method: "GET", url: messageUrl(id) + queryOf({ $select: FIELDS }), otherWay: true });
  return isOk(answer) ? answer.body as JsonMessage : refusalOf(answer);
}

async function fromFields(message: JsonMessage, missing: string | undefined, parse: ParseContext, id: string): Promise<ParsedMessage> {
  const from = addressOf(message.from) ?? addressOf(message.sender) ?? { email: "" };
  const headers = message.internetMessageHeaders ?? [];
  const html = missing === undefined && message.body?.contentType?.toLowerCase() === "html";
  const content = missing ?? message.body?.content ?? "";
  const lines = [
    `From: <${oneLine(from.email).replace(/[<>\s]/g, "")}>`,
    ...(message.sentDateTime ? [`Date: ${oneLine(message.sentDateTime)}`] : []),
    ...headers.filter(({ name }) => HEADERS.has(name?.trim().toLowerCase() ?? "")).map(({ name, value }) => `${name!.trim()}: ${oneLine(value ?? "")}`),
    `Content-Type: text/${html ? "html" : "plain"}; charset=utf-8`,
    "Content-Transfer-Encoding: base64",
    "",
    Buffer.from(content, "utf8").toString("base64").replace(/.{76}/g, "$&\r\n"),
    "",
  ];
  const parsed = await parseOrNote(lines.join("\r\n"), parse, id);
  const replyTo = addresses(message.replyTo);
  const messageId = message.internetMessageId?.trim().replace(/^<|>$/g, "");
  const report = headers.some(({ name, value }) => name?.toLowerCase() === "content-type" && /^\s*multipart\/report\b/i.test(value ?? ""));
  return {
    ...parsed,
    from,
    to: addresses(message.toRecipients),
    cc: addresses(message.ccRecipients),
    bcc: addresses(message.bccRecipients),
    subject: (message.subject ?? "").replace(/\u0000/g, "").replace(/[\r\n]+/g, " ").trim(),
    automated: parsed.automated || report,
    ...(messageId && { messageId }),
    ...(replyTo.length && { replyTo }),
  };
}

/** The message's files without their bytes. */
async function listFiles(client: GraphClient, id: string): Promise<Given<ProviderAttachment[]>> {
  const fields = "id,name,contentType,size,isInline";
  const ask = (url: string) => client.answer({ method: "GET", url, otherWay: true });
  const first = ($select: string) => ask(`${messageUrl(id)}/attachments${queryOf({ $select })}`);
  // The Content-ID an inline picture is shown by belongs to one kind of attachment only, so it is asked for by its type.
  let answer = await first(`${fields},microsoft.graph.fileAttachment/contentId`);
  if (answer.status === 400) answer = await first(fields);
  const list: JsonAttachment[] = [];
  for (;;) {
    if (!isOk(answer)) return refusalOf(answer);
    const page = answer.body as { value?: JsonAttachment[]; "@odata.nextLink"?: string } | undefined;
    list.push(...(page?.value ?? []));
    const next = page?.["@odata.nextLink"];
    if (!next || !page?.value?.length) break;
    answer = await ask(pathOf(next));
  }
  // A link to a file kept elsewhere has no bytes to give.
  return list.filter((file) => typeof file.id === "string" && !file["@odata.type"]?.endsWith("referenceAttachment")).map(fileFrom);
}

function fileFrom(file: JsonAttachment, index: number): ProviderAttachment {
  const item = file["@odata.type"]?.endsWith("itemAttachment");
  const mimeType = (file.contentType || (item ? "message/rfc822" : "application/octet-stream")).split(";")[0]!.trim().toLowerCase();
  const contentId = file.contentId?.trim().replace(/^<|>$/g, "");
  const name = cleanFilename(file.name ?? null) ?? `attachment-${index + 1}`;
  return {
    id: FILE + file.id,
    filename: item && !/\.\w{1,5}$/.test(name) ? `${name}.eml` : name,
    mimeType,
    size: typeof file.size === "number" ? file.size : 0,
    inline: Boolean(file.isInline && contentId && mimeType.startsWith("image/")),
    ...(contentId && { contentId }),
  };
}

function jsonOf(bytes: Uint8Array): JsonMessage | undefined {
  try {
    const data = JSON.parse(Buffer.from(bytes).toString("utf8")) as JsonMessage | null;
    return data && typeof data === "object" ? data : undefined;
  } catch {
    return undefined;
  }
}

function addressOf(recipient: Recipient | null | undefined): Address | undefined {
  const email = recipient?.emailAddress?.address?.trim().toLowerCase();
  if (!email) return undefined;
  const name = recipient?.emailAddress?.name?.replace(/\s+/g, " ").trim();
  return name && name.toLowerCase() !== email ? { name, email } : { email };
}

function addresses(recipients: readonly Recipient[] | undefined): Address[] {
  return (recipients ?? []).map(addressOf).filter((address): address is Address => address !== undefined);
}

/** A header's value on one line, so nothing in it can start a line of its own. */
function oneLine(value: string): string {
  return value.replace(/[\r\n\u0000]+/g, " ").trim();
}
