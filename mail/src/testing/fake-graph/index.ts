/**
 * A fake of Microsoft Graph's mail and of Microsoft's token endpoint, for one Outlook mailbox. It answers what the
 * Outlook provider asks as Microsoft's pages document it, and refuses what they say is refused; where they leave room
 * it takes the harder case, since no real account was there to compare with (docs/agents/mail-outlook.md). Faults are
 * put in with `failNext` and `before`.
 */
import type { OutlookCredentials } from "@usualmail/core";
import type { FetchLike } from "../../web-api.ts";
import { DeltaQuery, type DeltaOptions } from "./delta.ts";
import { FakeDrafts } from "./drafts.ts";
import { attachmentsJson, conditions, folderJson, listMessages, messageJson, QueryError, select, type Json } from "./resource.ts";
import { searchMessages } from "./search.ts";
import { fileId, FakeMailbox, type FakeFolder, type FakeMessage, type NewMessage } from "./store.ts";
import { FakeTokens } from "./token.ts";

export type { FakeFolder, FakeMessage } from "./store.ts";

const GRAPH = "https://graph.microsoft.com/v1.0";
const LOGIN = "https://login.microsoftonline.com";
/** Microsoft's limit for one app and one mailbox. */
const AT_ONCE = 4;

export interface FakeGraphOptions extends Partial<DeltaOptions> {
  /** The account's `mail`; null for one that has none, which then goes by `userPrincipalName`. */
  address: string | null;
  userPrincipalName?: string;
  displayName?: string;
  /** Where the account signs in. Default `common`. */
  tenant?: string;
  /** A registration without a secret (a public client). */
  publicClient?: boolean;
  now?: () => number;
  /** What Outlook's own folders are called here, by well-known name; null for one this mailbox doesn't have. */
  folders?: Partial<Record<string, string | null>>;
  /** The account has no mailbox. */
  noMailbox?: boolean;
  /** The most messages in one page of a delta query, whatever is asked for; and to ignore what is asked for. */
  deltaPage?: { most?: number; always?: number };
  /** An old refresh token stops working once a newer one was given. */
  strictTokens?: boolean;
  /** Access tokens last this many seconds. Default 3600. */
  tokenLifetime?: number;
  /** Every request takes this long. */
  latencyMs?: number;
  /** A sent draft takes this long to show up in Sent Items. */
  sentAfterMs?: number;
  /** An answer made from MIME is filled in from the mail it answers all the same: to its sender, under its subject. */
  prefillsReplies?: boolean;
  /** From this size on a file is uploaded, below it added in one request. Default 3 MB. */
  uploadFrom?: number;
}

export interface GraphFault {
  status?: number;
  code?: string;
  retryAfter?: number | string;
  /** Which requests it meets, by "METHOD /path?query"; parts of a batch are met only when it is given. */
  match?: RegExp;
  /** The connection breaks: before Graph took the request, after it carried it out, or it was never made. */
  drop?: "before" | "after" | "never";
}

export interface GraphRequest {
  method: string;
  /** The path and query, decoded; for the token endpoint and an upload, the whole address. */
  url: string;
  headers: Record<string, string>;
  body: string;
  /** Sent inside a batch. */
  part: boolean;
}

interface Answer {
  status: number;
  json?: Json;
  bytes?: Uint8Array;
  headers?: Record<string, string>;
}

export class FakeGraph {
  readonly mailbox: FakeMailbox;
  readonly tokens: FakeTokens;
  readonly delta: DeltaQuery;
  readonly drafts: FakeDrafts;
  readonly credentials: OutlookCredentials;
  /** Every request, parts of a batch each on their own after the batch itself. */
  readonly requests: GraphRequest[] = [];
  /** The most requests at once; a batch counts the four parts Graph works on at a time. */
  peakInFlight = 0;
  readonly #options: FakeGraphOptions;
  readonly #now: () => number;
  readonly #faults: Array<{ left: number; fault: GraphFault }> = [];
  readonly #hooks: Array<{ match: RegExp; action: () => void | Promise<void> }> = [];
  #inFlight = 0;

  constructor(options: FakeGraphOptions) {
    this.#options = options;
    this.#now = options.now ?? Date.now;
    this.mailbox = new FakeMailbox(this.#now, options.folders);
    this.delta = new DeltaQuery(this.mailbox, { filterCap: 5000, wholeEntries: false, missesReturns: false, ...options });
    this.drafts = new FakeDrafts(this.mailbox, this.#now, options.sentAfterMs ?? 0, options.uploadFrom);
    const clientId = "00000000-aaaa-bbbb-cccc-111111111111";
    const clientSecret = options.publicClient ? undefined : "client-secret-of-the-host";
    this.tokens = new FakeTokens({
      clientId,
      clientSecret,
      tenant: options.tenant ?? "common",
      now: this.#now,
      lifetime: options.tokenLifetime ?? 3600,
      strict: options.strictTokens ?? false,
    });
    this.credentials = { clientId, ...(clientSecret && { clientSecret }), refreshToken: this.tokens.newest, ...(options.tenant && { tenant: options.tenant }) };
  }

  /** Mail that has just arrived: unread, in the Inbox unless a rule filed it elsewhere (a folder's id or name). */
  deliver(raw: string | Uint8Array, message: Partial<NewMessage> = {}): Promise<FakeMessage> {
    return this.mailbox.add(Buffer.from(raw as Uint8Array), { ...message, folder: this.mailbox.folder(message.folder ?? "inbox").id });
  }

  /** The next `times` requests a fault meets go wrong. */
  failNext(times: number, fault: GraphFault): void {
    this.#faults.push({ left: times, fault });
  }

  clearFaults(): void {
    this.#faults.length = 0;
  }

  /** Does something once, just before the first request that matches is answered: what happens between two requests. */
  before(match: RegExp, action: () => void | Promise<void>): void {
    this.#hooks.push({ match, action });
  }

  /** The requests made since the last call, parts of a batch included. */
  taken(): GraphRequest[] {
    return this.requests.splice(0);
  }

  readonly fetch: FetchLike = async (input, init) => {
    const method = init.method ?? "GET";
    const headers = Object.fromEntries(new Headers(init.headers));
    const url = input.startsWith(GRAPH) ? decodeURIComponent(input.slice(GRAPH.length)) : input;
    this.requests.push({ method, url, headers, body: typeof init.body === "string" ? init.body : "", part: false });
    const parts = url === "/$batch" ? (JSON.parse(init.body as string) as { requests: Json[] }).requests : undefined;
    const weight = parts ? Math.min(AT_ONCE, parts.length) : 1;
    this.#inFlight += weight;
    this.peakInFlight = Math.max(this.peakInFlight, this.#inFlight);
    try {
      const crowded = this.#inFlight > AT_ONCE;
      await new Promise((resolve) => setTimeout(resolve, this.#options.latencyMs ?? 0));
      await this.#hook(`${method} ${url}`);
      const fault = this.#fault(`${method} ${url}`, false);
      if (fault?.drop === "never") throw Object.assign(new TypeError("fetch failed"), { cause: { code: "ECONNREFUSED" } });
      if (fault?.drop === "before") throw broken(input);
      const refusing = fault && !fault.drop ? fault : crowded ? { status: 429, code: "ApplicationThrottled", retryAfter: 1 } : undefined;
      const response = refusing ? toResponse(refusal(refusing)) : await this.#answer(input, init, parts);
      if (fault?.drop === "after") throw broken(input);
      response.headers.set("date", new Date(this.#now()).toUTCString());
      return response;
    } finally {
      this.#inFlight -= weight;
    }
  };

  async #answer(input: string, init: RequestInit, parts: Json[] | undefined): Promise<Response> {
    if (input.startsWith(LOGIN)) return this.tokens.answer(input.slice(LOGIN.length), new URLSearchParams(init.body as string));
    if (input.startsWith("https://outlook.office.com/")) return this.drafts.upload(input, init);
    if (!input.startsWith(GRAPH)) throw new TypeError("fetch failed");
    const headers = new Headers(init.headers);
    if (!this.tokens.accepts(headers.get("authorization"))) return toResponse(refusal({ status: 401, code: "InvalidAuthenticationToken" }));
    if (!parts) return toResponse(await this.#handle(init.method ?? "GET", input.slice(GRAPH.length), headers, init.body as string | undefined));
    if (parts.length > 20) return toResponse(refusal({ status: 400, code: "BadRequest" }));
    const responses: Json[] = [];
    for (const part of parts) responses.push(await this.#part(part));
    // Microsoft: the answers may come in another order than the requests.
    return Response.json({ responses: responses.reverse() });
  }

  async #part(part: Json): Promise<Json> {
    const url = String(part.url);
    const line = `${String(part.method)} ${decodeURIComponent(url)}`;
    const headers = new Headers(part.headers as Record<string, string>);
    const body = part.body === undefined ? undefined : JSON.stringify(part.body);
    this.requests.push({ method: String(part.method), url: decodeURIComponent(url), headers: Object.fromEntries(headers), body: body ?? "", part: true });
    await this.#hook(line);
    const untyped = body !== undefined && !headers.has("content-type");
    const fault = this.#fault(line, true) ?? (untyped ? { status: 400, code: "BadRequest" } : undefined);
    const answer = fault ? refusal(fault) : await this.#handle(String(part.method), url, headers, body);
    const said = answer.bytes ? Buffer.from(answer.bytes).toString("base64") : answer.json;
    return { id: part.id, status: answer.status, headers: answer.headers ?? {}, body: said };
  }

  async #hook(line: string): Promise<void> {
    const index = this.#hooks.findIndex(({ match }) => match.test(line));
    if (index >= 0) await this.#hooks.splice(index, 1)[0]!.action();
  }

  #fault(line: string, part: boolean): GraphFault | undefined {
    const met = this.#faults.find(({ left, fault }) => left > 0 && (fault.match ? fault.match.test(line) : !part));
    if (met) met.left--;
    return met?.fault;
  }

  async #handle(method: string, url: string, headers: Headers, body: string | undefined): Promise<Answer> {
    this.drafts.arrive();
    try {
      const at = new URL(GRAPH + url);
      const under = at.pathname.slice(new URL(GRAPH).pathname.length).replace(/\((?:'|%27)(.*?)(?:'|%27)\)/g, "/$1");
      const path = under.split("/").slice(1).map(decodeURIComponent);
      const immutable = /IdType="ImmutableId"/.test(headers.get("prefer") ?? "");
      return await this.#route(method, path, at.searchParams, headers, body, (message) => (immutable ? message.id : message.movingId));
    } catch (error) {
      if (error instanceof QueryError) return refusal({ status: error.status, code: error.code });
      // A mistake in here must not look like a connection that broke, which the provider would patiently try again.
      console.error("FakeGraph failed on", method, url, error);
      return refusal({ status: 418, code: "MistakeInTheFake" });
    }
  }

  async #route(
    method: string,
    path: string[],
    query: URLSearchParams,
    headers: Headers,
    body: string | undefined,
    idOf: (message: FakeMessage) => string,
  ): Promise<Answer> {
    const [me, kind, id, more, extra, last] = path;
    if (me !== "me") throw new QueryError(400, "BadRequest");
    if (kind === undefined) return ok(select(this.#account(), query.get("$select") ?? undefined));
    if (this.#options.noMailbox) throw new QueryError(404, "MailboxNotEnabledForRESTAPI");
    if (kind === "mailFolders") return this.#folders(method, id, [more, extra].filter(Boolean).join("/"), query, headers, body, idOf);
    if (kind !== "messages") throw new QueryError(400, "BadRequest");
    const show = (message: FakeMessage, fields = query.get("$select") ?? undefined) => select(messageJson(message, idOf(message)), fields);
    const mime = headers.get("content-type")?.startsWith("text/plain") === true;
    if (id === undefined) {
      if (method === "GET") return this.#list(query, show);
      if (method === "POST" && mime) return { status: 201, json: show(await this.drafts.create(body ?? "")) };
      throw new QueryError(400, "BadRequest");
    }
    const message = this.mailbox.find(id);
    if (!message) throw /^AA/.test(id) ? new QueryError(404, "ErrorItemNotFound") : new QueryError(400, "ErrorInvalidIdMalformed");
    const json = () => JSON.parse(body ?? "{}") as Json;
    switch (`${method} ${[more, extra === undefined || extra === "createUploadSession" ? extra : "{id}", last].filter(Boolean).join("/")}`) {
      case "GET ": return ok(show(message));
      case "GET $value": return { status: 200, bytes: message.mime, headers: { "content-type": "text/plain" } };
      case "PATCH ": return ok(show(await this.#patch(message, json())));
      case "DELETE ": {
        // Microsoft's page doesn't say where a deleted message goes: here into Deleted Items first, as in Outlook.
        const bin = this.mailbox.known("deleteditems").id;
        if (message.folder === bin) this.mailbox.remove(message);
        else this.mailbox.move(message, bin);
        return { status: 204 };
      }
      case "POST move":
        this.mailbox.move(message, this.#folder(String(json().destinationId)).id);
        return { status: 201, json: show(message, undefined) };
      case "POST createReply":
        if (!mime) throw new QueryError(400, "BadRequest");
        return { status: 201, json: show(await this.drafts.answer(message, body ?? "", this.#options.prefillsReplies ?? false)) };
      case "POST send":
        this.drafts.send(message);
        return { status: 202 };
      case "GET attachments": {
        const listed = (file: Json) => select(file, query.get("$select") ?? undefined);
        return ok(paged(attachmentsJson(message), `/me/messages/${encodeURIComponent(id)}/attachments`, query, listed));
      }
      case "POST attachments": return { status: 201, json: await this.drafts.addFile(message, json()) };
      case "POST attachments/createUploadSession":
        return { status: 201, json: this.drafts.openSession(message, json().AttachmentItem as Json | undefined) };
      case "GET attachments/{id}/$value": return this.#file(message, extra!);
      default: throw new QueryError(405, "BadRequest");
    }
  }

  #account(): Json {
    const { address, userPrincipalName, displayName } = this.#options;
    return { id: "87d349ed-44d7-43e1-9a83-5f2406dee5bd", displayName: displayName ?? null, mail: address, userPrincipalName: userPrincipalName ?? address };
  }

  #folder(name: string): FakeFolder {
    const folder = this.mailbox.folders.get(name) ?? [...this.mailbox.folders.values()].find((f) => f.known === name.toLowerCase());
    if (!folder) throw new QueryError(404, "ErrorItemNotFound");
    return folder;
  }

  #folders(
    method: string,
    id: string | undefined,
    more: string,
    query: URLSearchParams,
    headers: Headers,
    body: string | undefined,
    idOf: (message: FakeMessage) => string,
  ): Answer {
    const show = (folder: FakeFolder) => select(folderJson(this.mailbox, folder), query.get("$select") ?? undefined);
    if (id === undefined && method === "POST") {
      const name = String((JSON.parse(body ?? "{}") as Json).displayName ?? "");
      if (this.mailbox.children(null).some((folder) => folder.name.toLowerCase() === name.toLowerCase())) throw new QueryError(409, "ErrorFolderExists");
      return { status: 201, json: show(this.mailbox.addFolder(name)) };
    }
    if (method !== "GET") throw new QueryError(405, "BadRequest");
    const folder = id === undefined ? null : this.#folder(id);
    if (more === "messages/delta") return this.#delta(folder!, query, headers, idOf);
    if (folder && !more) return ok(show(folder));
    if (more && more !== "childFolders") throw new QueryError(400, "BadRequest");
    const folders = this.mailbox.children(folder?.id ?? null).filter((child) => !child.hidden);
    const path = folder ? `/me/mailFolders/${encodeURIComponent(folder.id)}/childFolders` : "/me/mailFolders";
    return ok(paged(folders, path, query, show));
  }

  #delta(folder: FakeFolder, query: URLSearchParams, headers: Headers, idOf: (message: FakeMessage) => string): Answer {
    const asked = Number(/odata\.maxpagesize=(\d+)/.exec(headers.get("prefer") ?? "")?.[1] ?? 10);
    const { most = 1000, always } = this.#options.deltaPage ?? {};
    let token = query.get("$skiptoken") ?? query.get("$deltatoken");
    if (token === null) {
      const filter = conditions(query.get("$filter") ?? undefined);
      const from = /^receivedDateTime ge (\S+)$/.exec(query.get("$filter") ?? "")?.[1];
      if (filter.length && from === undefined) throw new QueryError(400, "ErrorInvalidUrlQueryFilter");
      token = this.delta.first(folder.id, query.get("$select") ?? undefined, from === undefined ? undefined : Date.parse(from));
    } else if (query.has("$select") || query.has("$filter")) throw new QueryError(400, "BadRequest");
    const page = this.delta.page(token, always ?? Math.min(asked, most), idOf, (message, fields) => select(messageJson(message, idOf(message)), fields));
    if (!page) throw new QueryError(410, "SyncStateNotFound");
    const link = (name: string, value: string) => `${GRAPH}/me/mailFolders('${encodeURIComponent(folder.id)}')/messages/delta?${name}=${value}`;
    return ok({
      value: page.value,
      ...(page.next !== undefined && { "@odata.nextLink": link("$skiptoken", page.next) }),
      ...(page.delta !== undefined && { "@odata.deltaLink": link("$deltatoken", page.delta) }),
    });
  }

  #list(query: URLSearchParams, show: (message: FakeMessage) => Json): Answer {
    const search = query.get("$search");
    if (search !== null && (query.has("$filter") || query.has("$orderby"))) throw new QueryError(400, "SearchWithFilter");
    const all = this.mailbox.all();
    const found = search !== null ? searchMessages(all, search) : listMessages(all, query.get("$filter") ?? undefined, query.get("$orderby") ?? undefined);
    return ok({ ...(query.get("$count") === "true" && { "@odata.count": found.length }), ...paged(found, "/me/messages", query, show) });
  }

  async #patch(message: FakeMessage, changes: Json): Promise<FakeMessage> {
    if (typeof changes.isRead === "boolean") this.mailbox.setRead(message, changes.isRead);
    if (Array.isArray(changes.categories)) this.mailbox.setCategories(message, changes.categories as string[]);
    await this.drafts.change(message, changes);
    return message;
  }

  #file(message: FakeMessage, id: string): Answer {
    if (message.links.some((_, index) => fileId(message, `link-${index}`) === id)) throw new QueryError(405, "ErrorInvalidOperation");
    const index = message.email.attachments.findIndex((_, at) => fileId(message, at) === id);
    if (index < 0) throw new QueryError(404, "ErrorItemNotFound");
    return { status: 200, bytes: new Uint8Array(message.email.attachments[index]!.content as ArrayBuffer) };
  }
}

/** One page of a list, with the link to the next as Graph writes it. */
function paged<T>(all: readonly T[], path: string, query: URLSearchParams, show: (item: T) => Json): Json {
  const top = Number(query.get("$top") ?? 10);
  const skip = Number(query.get("$skip") ?? 0);
  if (!Number.isInteger(top) || top < 1 || top > 1000) throw new QueryError(400, "ErrorInvalidParameter");
  const next = new URLSearchParams(query);
  next.set("$skip", String(skip + top));
  return { value: all.slice(skip, skip + top).map((item) => show(item)), ...(all.length > skip + top && { "@odata.nextLink": `${GRAPH}${path}?${next}` }) };
}

function ok(json: Json): Answer {
  return { status: 200, json };
}

function refusal({ status = 500, code = "ErrorInternalServerError", retryAfter }: GraphFault): Answer {
  return {
    status,
    json: { error: { code, message: "microsoft-words-not-for-people", innerError: { "request-id": "0", date: "2026-01-01T00:00:00" } } },
    ...(retryAfter !== undefined && { headers: { "retry-after": String(retryAfter) } }),
  };
}

function toResponse({ status, json, bytes, headers }: Answer): Response {
  const body = bytes ? (bytes as Uint8Array<ArrayBuffer>) : json === undefined ? null : JSON.stringify(json);
  return new Response(body, { status, headers: { ...(json && { "content-type": "application/json" }), ...headers } });
}

/** What Node's fetch throws when a connection breaks; the address in it must never be shown. */
function broken(address: string): Error {
  return Object.assign(new TypeError(`fetch failed for ${address}`), { cause: { code: "ECONNRESET" } });
}
