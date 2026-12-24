/**
 * Drafts made from MIME, files added to them in one request or by an upload session, and sending, as Microsoft documents
 * them. Where it leaves room, the harder case: a draft gets a Message-ID of the mailbox's own, one made outside
 * `createReply` begins a conversation of its own, and a sent draft may take a while to show up in Sent Items.
 */
import { randomBytes } from "node:crypto";
import { QueryError, type Json } from "./resource.ts";
import { parse, withFile, withHeader, type FakeFile, type FakeMailbox, type FakeMessage } from "./store.ts";

const MB = 1024 * 1024;
/** One request's body, one range of an upload, and one file. */
const MOST = { request: 4 * MB, range: 4 * MB, file: 150 * MB } as const;

interface Session {
  message: string;
  file: Omit<FakeFile, "bytes">;
  size: number;
  bytes: Buffer;
}

export class FakeDrafts {
  readonly #mailbox: FakeMailbox;
  readonly #now: () => number;
  readonly #sessions = new Map<string, Session>();
  readonly #onItsWay: Array<{ message: FakeMessage; at: number }> = [];
  /** How long a sent draft takes to show up in Sent Items. */
  readonly #delay: number;
  /** A file is added in one request below this size, and uploaded from it on. */
  readonly #uploadFrom: number;
  /** What was sent, as it stood then. */
  readonly sent: FakeMessage[] = [];

  constructor(mailbox: FakeMailbox, now: () => number, delay: number, uploadFrom = 3 * MB) {
    this.#mailbox = mailbox;
    this.#now = now;
    this.#delay = delay;
    this.#uploadFrom = uploadFrom;
  }

  get sessions(): number {
    return this.#sessions.size;
  }

  async create(base64: string, conversationId?: string): Promise<FakeMessage> {
    if (base64.length > MOST.request) throw new QueryError(413, "ErrorMessageSizeExceeded");
    if (!/^[A-Za-z0-9+/=\s]+$/.test(base64)) throw new QueryError(400, "ErrorMimeContentInvalidBase64String");
    const messageId = `<${randomBytes(9).toString("hex").toUpperCase()}@OUTLOOK.EXAMPLE>`;
    const draft = await this.#mailbox.add(withHeader(Buffer.from(base64, "base64"), "Message-ID", messageId), {
      folder: this.#mailbox.known("drafts").id, isRead: true, isDraft: true, ...(conversationId !== undefined && { conversationId }),
    });
    // Never by its In-Reply-To: only an answer made from the message itself is known to join its conversation.
    if (conversationId === undefined) draft.conversationId = `AAQkOWN${randomBytes(12).toString("base64url")}=`;
    return draft;
  }

  /** An answer to a mail, in its conversation. */
  async answer(original: FakeMessage, base64: string, prefill: boolean): Promise<FakeMessage> {
    const draft = await this.create(base64, original.conversationId);
    if (prefill) {
      const toRecipients = [{ emailAddress: { address: original.email.from?.address } }];
      await this.change(draft, { subject: `RE: ${original.email.subject ?? ""}`, toRecipients });
    }
    return draft;
  }

  /** Whom a draft goes to and its subject, which only a draft lets anyone change. */
  async change(draft: FakeMessage, changes: Json): Promise<void> {
    const names = { subject: "Subject", toRecipients: "To", ccRecipients: "Cc", bccRecipients: "Bcc" };
    const wanted = Object.entries(names).filter(([field]) => field in changes);
    if (!wanted.length) return;
    if (!draft.isDraft) throw new QueryError(400, "ErrorInvalidPropertySet");
    for (const [field, header] of wanted) {
      const value = changes[field];
      draft.mime = withHeader(draft.mime, header, Array.isArray(value) ? value.map(written).join(", ") : word(String(value)));
    }
    draft.email = await parse(draft.mime);
  }

  async addFile(draft: FakeMessage, item: Json): Promise<Json> {
    const bytes = Buffer.from(String(item.contentBytes ?? ""), "base64");
    if (item["@odata.type"] !== "#microsoft.graph.fileAttachment") throw new QueryError(400, "ErrorInvalidAttachment");
    if (bytes.byteLength >= this.#uploadFrom) throw new QueryError(413, "ErrorRequestEntityTooLarge");
    await this.#attach(draft, { ...described(item), bytes });
    return { id: `AAMkNew=${draft.email.attachments.length}`, name: item.name, size: bytes.byteLength };
  }

  openSession(draft: FakeMessage, item: Json | undefined): Json {
    const size = Number(item?.size);
    if (item?.attachmentType !== "file" || !Number.isInteger(size) || !item.name) throw new QueryError(400, "ErrorInvalidParameter");
    if (size < this.#uploadFrom) throw new QueryError(400, "ErrorAttachmentSizeShouldNotBeLessThanMinimumSize");
    if (size > MOST.file) throw new QueryError(400, "ErrorAttachmentSizeLimitExceeded");
    const session = `AttachmentSessions('${randomBytes(6).toString("hex")}')?authtoken=upload-secret-${randomBytes(18).toString("base64url")}`;
    const uploadUrl = `https://outlook.office.com/api/v2.0/Users('me')/Messages('x')/${session}`;
    this.#sessions.set(uploadUrl, { message: draft.id, file: described(item), size, bytes: Buffer.alloc(0) });
    return { uploadUrl, expirationDateTime: new Date(this.#now() + 3_600_000).toISOString(), nextExpectedRanges: ["0-"] };
  }

  /** A request to an upload address, which carries its own token and takes no other. */
  async upload(address: string, init: RequestInit): Promise<Response> {
    const session = this.#sessions.get(address);
    const headers = new Headers(init.headers);
    if (headers.has("authorization")) return refused(401, "InvalidAuthenticationToken");
    if (!session) return refused(404, "ErrorItemNotFound");
    if (init.method === "DELETE") {
      this.#sessions.delete(address);
      return new Response(null, { status: 204 });
    }
    const [, from, to, total] = /^bytes (\d+)-(\d+)\/(\d+)$/.exec(headers.get("content-range") ?? "")?.map(Number) ?? [];
    const bytes = Buffer.from(init.body as Uint8Array);
    const next = from === session.bytes.byteLength && total === session.size && to! - from + 1 === bytes.byteLength;
    if (!next || bytes.byteLength > MOST.range) return refused(400, "ErrorInvalidRange");
    session.bytes = Buffer.concat([session.bytes, bytes]);
    if (session.bytes.byteLength < session.size) return Response.json({ nextExpectedRanges: [String(session.bytes.byteLength)] });
    const draft = this.#mailbox.messages.get(session.message);
    if (!draft) return refused(404, "ErrorItemNotFound");
    await this.#attach(draft, { ...session.file, bytes: session.bytes });
    this.#sessions.delete(address);
    return new Response(null, { status: 201, headers: { location: "https://outlook.office.com/api/v2.0/Users('me')/Messages('x')/Attachments('y')" } });
  }

  send(draft: FakeMessage): void {
    if (!draft.isDraft) throw new QueryError(400, "ErrorInvalidOperation");
    if (![draft.email.to, draft.email.cc, draft.email.bcc].some((list) => list?.length)) throw new QueryError(400, "ErrorInvalidRecipients");
    this.sent.push(draft);
    this.#mailbox.takeOut(draft);
    this.#onItsWay.push({ message: draft, at: this.#now() + this.#delay });
    this.arrive();
  }

  /** Puts what was sent into Sent Items once its time has come. */
  arrive(): void {
    for (const entry of [...this.#onItsWay]) {
      if (entry.at > this.#now()) continue;
      this.#onItsWay.splice(this.#onItsWay.indexOf(entry), 1);
      Object.assign(entry.message, { isDraft: false, sent: entry.at, received: entry.at });
      this.#mailbox.putBack(entry.message, this.#mailbox.known("sentitems").id);
    }
  }

  async #attach(draft: FakeMessage, file: FakeFile): Promise<void> {
    draft.mime = withFile(draft.mime, file);
    draft.email = await parse(draft.mime);
  }
}

function written({ emailAddress }: { emailAddress?: { name?: string; address?: string } }): string {
  if (!emailAddress?.address) throw new QueryError(400, "ErrorInvalidRecipients");
  return emailAddress.name ? `${word(emailAddress.name)} <${emailAddress.address}>` : emailAddress.address;
}

/** Text as a header holds it, whatever its letters. */
function word(text: string): string {
  return /^[\w .:?!-]*$/.test(text) ? text : `=?utf-8?B?${Buffer.from(text).toString("base64")}?=`;
}

function described(item: Json): Omit<FakeFile, "bytes"> {
  return {
    name: String(item.name ?? ""),
    type: String(item.contentType ?? "application/octet-stream"),
    inline: item.isInline === true,
    ...(typeof item.contentId === "string" && { contentId: item.contentId }),
  };
}

function refused(status: number, code: string): Response {
  return Response.json({ error: { code, message: "microsoft-words-not-for-people" } }, { status });
}
