/**
 * Reading Outlook's messages and turning them into ProviderMessages with the MIME parser the other providers use. Graph
 * writes a message out as MIME (`$value`), its size not known before: it is read as a stream, and one that turns out
 * larger than `largeMessageBytes` is dropped and read from its fields instead (large.ts), without its files' bytes.
 * So is one Outlook can't write out as MIME.
 *
 * Memory stays bounded per message: a few are read and converted at once (`MessageLimits.gate`, shared by sync, opening
 * a conversation and attachments, and by every provider a host gives the same gate), each dropped once converted.
 */
import type { ProviderAttachment, ProviderMessage } from "@usualmail/core";
import { attachmentBytes, parseOrNote, type ParseContext, type ParsedMessage } from "../message/parse.ts";
import type { Names } from "../names.ts";
import type { Gate } from "../web-api.ts";
import { errorOf, messageUrl, readUpTo, refusalOf, type GraphClient, type GraphError } from "./client.ts";
import type { Role } from "./folders.ts";
import { fileOf, readFromFields } from "./large.ts";
import { placementOf } from "./placement.ts";

/** What is asked of a message beside its content: where it is, its flags, and its dates. */
export const STATE_FIELDS = "id,parentFolderId,conversationId,isRead,isDraft,categories,receivedDateTime,sentDateTime,createdDateTime";

export interface GraphMessage {
  id: string;
  parentFolderId?: string;
  conversationId?: string;
  isRead?: boolean;
  isDraft?: boolean;
  categories?: string[];
  receivedDateTime?: string;
  sentDateTime?: string;
  createdDateTime?: string;
  /** When it was last changed, a move included as far as Microsoft shows. Asked for only where that matters. */
  lastModifiedDateTime?: string;
}

/** How much of a mailbox the provider holds at once. */
export interface MessageLimits {
  /** Messages whose MIME is larger are read without their files' bytes, and at most this much of their text. */
  largeMessageBytes: number;
  /** Messages read and converted at once, and attachments downloaded at once. */
  gate: Gate;
}

export interface ReadContext {
  client: GraphClient;
  names: Names;
  limits: MessageLimits;
}

/** The message whole, or undefined when Outlook no longer has it. `role` is what the folder it is in means. */
export async function readMessage(context: ReadContext, message: GraphMessage, role: Role): Promise<ProviderMessage | undefined> {
  const parse: ParseContext = { ownAddresses: [], ...(message.receivedDateTime && { receivedAt: new Date(message.receivedDateTime) }) };
  const parsed = await context.limits.gate.run(async () => {
    const limit = context.limits.largeMessageBytes;
    const mime = await readMime(context.client, message.id, limit);
    if (mime === "gone") return undefined;
    if (!(mime instanceof Uint8Array)) return readFromFields(context.client, message.id, limit, parse);
    const whole = await parseOrNote(mime, parse, message.id);
    return { ...whole, attachments: whole.attachments.map(numbered) };
  });
  return parsed && finish(parsed, message, role, context.names);
}

/**
 * A message's MIME: `large` once more than `limit` bytes of it came, `gone` when Outlook no longer has the message, and
 * the error when it has it but can't write it out.
 */
async function readMime(client: GraphClient, id: string, limit: number): Promise<Uint8Array | "large" | "gone" | GraphError> {
  const answer = await client.read({ method: "GET", url: `${messageUrl(id)}/$value`, slow: true, otherWay: true }, (response) => readUpTo(response, limit));
  return "value" in answer ? answer.value : refusalOf(answer.failed);
}

function finish(parsed: ParsedMessage, message: GraphMessage, role: Role, names: Names): ProviderMessage {
  // From naming the mailbox proves nothing (anyone can write it): only its Sent Items folder makes mail its own.
  const { fromSelf: _fromSelf, threadKey: _ignored, ...rest } = parsed;
  return {
    ...rest,
    ref: message.id,
    // A message always has one; its own id keeps one without it a conversation of its own.
    threadKey: message.conversationId || message.id,
    seen: message.isRead === true,
    outgoing: role === "sent",
    placement: placementOf(role, message.categories ?? [], names),
  };
}

/**
 * An attachment's id with its size beside its position. Outlook writes the MIME anew each time it is asked, so a file
 * is only served from its position when the size there is still the one it had.
 */
function numbered(attachment: ProviderAttachment): ProviderAttachment {
  return { ...attachment, id: `${attachment.id}.${attachment.size}` };
}

const GONE = "Outlook no longer has this message.";
const NO_SUCH = "The message has no such attachment.";

export function readAttachment(context: ReadContext, ref: string, attachmentId: string): Promise<Uint8Array> {
  return context.limits.gate.run(async () => {
    const file = fileOf(attachmentId);
    if (file !== undefined) {
      const url = `${messageUrl(ref)}/attachments/${encodeURIComponent(file)}/$value`;
      const answer = await context.client.read({ method: "GET", url, slow: true }, bytesOf);
      if ("value" in answer) return answer.value;
      throw answer.failed.status === 404 ? new Error("Outlook no longer has this file.") : errorOf(answer.failed);
    }
    const [, index, size] = /^(\d{1,5})\.(\d{1,12})$/.exec(attachmentId) ?? [];
    if (index === undefined) throw new Error(NO_SUCH);
    // Its MIME was within the limit when it was stored, so it is read whole here.
    const mime = await context.client.read({ method: "GET", url: `${messageUrl(ref)}/$value`, slow: true }, bytesOf);
    if ("failed" in mime) throw mime.failed.status === 404 ? new Error(GONE) : errorOf(mime.failed);
    const files = await attachmentBytes(mime.value);
    const there = files[Number(index)];
    if (there?.byteLength === Number(size)) return there;
    const same = files.filter((bytes) => bytes.byteLength === Number(size));
    if (same.length === 1) return same[0]!;
    throw new Error(NO_SUCH);
  });
}

async function bytesOf(response: Response): Promise<Uint8Array> {
  return new Uint8Array(await response.arrayBuffer());
}
