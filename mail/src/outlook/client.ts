/**
 * A small Microsoft Graph client for one mailbox: immutable ids asked for on every request, at most four requests in
 * flight (slots.ts), Microsoft's waits kept to, failures that may pass tried again, and up to twenty requests sent in
 * one batch with each part's own answer. `fetch` is given, so tests can talk to a fake of Graph.
 *
 * Errors say what happened in our own words with Graph's code: Microsoft asks that its messages aren't shown to people
 * and that only codes are acted on. No token, secret or upload address is ever part of one.
 */
import { backoffMs, neverConnected, type Clock, type FetchLike } from "../web-api.ts";
import type { Slots } from "./slots.ts";
import { MicrosoftTokenError, type TokenKeeper } from "./token.ts";

export const GRAPH = "https://graph.microsoft.com/v1.0";
/** Graph's limit for one batch. */
export const BATCH_SIZE = 20;
/** Reading or sending a whole message or file takes as long as the connection needs: five minutes at least. */
const SLOW_MS = 5 * 60_000;
/** Failures that only say Microsoft is busy. */
const BUSY = new Set([408, 429, 503, 509]);
/** Failures that may pass too, but may be about what was asked for (a message Outlook can't write out). */
const FAULTS = new Set([500, 502, 504]);
const RETRY = new Set([...BUSY, ...FAULTS]);

export interface GraphCall {
  method: "GET" | "POST" | "PATCH" | "DELETE";
  /** The path and query under `GRAPH`, encoded: "/me/messages?$top=5". */
  url: string;
  json?: unknown;
  /** A MIME message in base64, which Graph takes as text/plain. */
  mime?: string;
  /** A preference besides immutable ids, for example "odata.maxpagesize=50". */
  prefer?: string;
  /**
   * For what must not happen twice (making a draft, sending it): tried again only when Microsoft said it didn't take it
   * (408, 429, 509) or was never reached. Anything unclear is `OutcomeUnknown`.
   */
  once?: boolean;
  /** A whole message or file is read or sent. */
  slow?: boolean;
  /** There is another way to get this, so a failure that isn't about load (500, 502, 504) is tried again only twice. */
  otherWay?: boolean;
}

/** What Graph answered, good or not: a batch's part has only this. */
export interface GraphAnswer {
  status: number;
  body: unknown;
  retryAfter?: string | null;
}

/** Graph refused a request, for a reason its code gives. */
export class GraphError extends Error {
  readonly status: number;
  /** Graph's error codes, the outer one first, then the more exact ones inside it. */
  readonly codes: readonly string[];

  constructor(status: number, codes: readonly string[], message?: string) {
    super(message ?? wordsFor(status, codes));
    this.name = "GraphError";
    this.status = status;
    this.codes = codes;
  }
}

/** Graph couldn't be reached, or an answer broke off, even after the retries: may pass. */
export class GraphUnreachable extends Error {
  constructor(message: string) {
    super(message);
    this.name = "GraphUnreachable";
  }
}

/** An answer that can't be read as Graph documents it. */
export class GraphDataError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "GraphDataError";
  }
}

/** A `once` request Graph may have carried out although no good answer came. */
export class OutcomeUnknown extends Error {
  constructor(message: string) {
    super(message);
    this.name = "OutcomeUnknown";
  }
}

export interface GraphClientOptions {
  fetch: FetchLike;
  clock: Clock;
  token: TokenKeeper;
  slots: Slots;
  /** Retries after the first try. */
  maxRetries: number;
  timeoutMs: number;
}

type Exchange<T> = { ok: true; value: T; token: string } | { ok: false; answer: GraphAnswer; token: string };

export class GraphClient {
  readonly #options: GraphClientOptions;
  /** How far Microsoft's clock is from this machine's, from the Date of its answers. */
  #offset = 0;

  constructor(options: GraphClientOptions) {
    this.#options = options;
  }

  /** The time by Microsoft's clock, which stamps the mail: a server whose own clock is off judges mail's age rightly. */
  now(): number {
    return this.#options.clock.now() + this.#offset;
  }

  sleep(ms: number): Promise<void> {
    return this.#options.clock.sleep(ms);
  }

  /** The good answer's JSON (undefined when it has none), or a thrown `GraphError`. */
  async request<T>(call: GraphCall): Promise<T> {
    const answer = await this.answer(call);
    if (!isOk(answer)) throw errorOf(answer);
    return answer.body as T;
  }

  /** What Graph answered once failures that may pass were tried again, good or not. */
  async answer(call: GraphCall): Promise<GraphAnswer> {
    const result = await this.#exchange(call, 1, jsonOf);
    return result.ok ? { status: 200, body: result.value } : result.answer;
  }

  /** Reads a good answer's body with `read` (a stream, say), while it still holds its place among the requests. */
  async read<T>(call: GraphCall, read: (response: Response) => Promise<T>): Promise<{ value: T } | { failed: GraphAnswer }> {
    const result = await this.#exchange(call, 1, read, "*/*");
    return result.ok ? { value: result.value } : { failed: result.answer };
  }

  /** Sends the calls in batches of twenty. The answers are in the calls' order, each its own: one can fail alone. */
  async batch(calls: readonly GraphCall[]): Promise<GraphAnswer[]> {
    const answers: GraphAnswer[] = [];
    for (let from = 0; from < calls.length; from += BATCH_SIZE) answers.push(...await this.#batch(calls.slice(from, from + BATCH_SIZE)));
    return answers;
  }

  async #batch(calls: readonly GraphCall[]): Promise<GraphAnswer[]> {
    if (calls.length === 1) return [await this.answer(calls[0]!)];
    const answers: GraphAnswer[] = calls.map(() => ({ status: 500, body: undefined }));
    let left = calls.map((_, index) => index);
    let renewed = false;
    for (let attempt = 0; ; attempt++) {
      const requests = left.map((index) => partOf(String(index), calls[index]!));
      const result = await this.#exchange({ method: "POST", url: "/$batch", json: { requests } }, left.length, partsOf);
      if (!result.ok) throw errorOf(result.answer);
      for (const index of left) answers[index] = result.value.get(String(index)) ?? { status: 500, body: undefined };
      const refused = left.filter((index) => answers[index]!.status === 401);
      if (refused.length && renewed) throw refusedToken();
      const again = left.filter((index) => answers[index]!.status === 401 || RETRY.has(answers[index]!.status));
      if (!again.length || (attempt >= this.#options.maxRetries && !refused.length)) return answers;
      if (refused.length) {
        renewed = true;
        await this.#options.token.accessToken(result.token);
      }
      const waits = again.map((index) => answers[index]!).filter((answer) => answer.status !== 401);
      if (waits.length) await this.#wait(attempt, waits);
      left = again;
    }
  }

  /** One request, its retries and its token. The body is read while the request still holds its slots. */
  async #exchange<T>(call: GraphCall, weight: number, read: (response: Response) => Promise<T>, accept = "application/json"): Promise<Exchange<T>> {
    const { fetch, slots, maxRetries, timeoutMs } = this.#options;
    let refused: string | undefined;
    for (let attempt = 0; ; attempt++) {
      const token = await this.#options.token.accessToken(refused);
      let result: Exchange<T>;
      try {
        result = await slots.run(weight, async (): Promise<Exchange<T>> => {
          const response = await fetch(GRAPH + call.url, {
            method: call.method,
            headers: { authorization: `Bearer ${token}`, accept, ...headersOf(call) },
            signal: AbortSignal.timeout(call.slow ? Math.max(timeoutMs, SLOW_MS) : timeoutMs),
            ...(call.mime !== undefined ? { body: call.mime } : call.json !== undefined && { body: JSON.stringify(call.json) }),
          });
          this.#tellTime(response.headers.get("date"));
          if (response.ok) return { ok: true, value: await read(response), token };
          return { ok: false, answer: { status: response.status, body: await failureOf(response), retryAfter: response.headers.get("retry-after") }, token };
        });
      } catch (error) {
        if (error instanceof GraphDataError) throw error;
        if (call.once && !neverConnected(error)) throw new OutcomeUnknown("The connection to Microsoft broke off");
        if (attempt >= maxRetries) throw new GraphUnreachable(`Couldn't reach Microsoft: ${reasonOf(error)}.`);
        await this.sleep(backoffMs(attempt, null, this.now()));
        continue;
      }
      if (result.ok) return result;
      const { status } = result.answer;
      if (status === 401) {
        if (refused !== undefined) throw refusedToken();
        refused = token;
        continue;
      }
      if (call.once && status >= 500 && status !== 509) throw new OutcomeUnknown(`Microsoft had a problem of its own (${status})`);
      if (!RETRY.has(status) || attempt >= (call.otherWay && FAULTS.has(status) ? Math.min(2, maxRetries) : maxRetries)) return result;
      await this.#wait(attempt, [result.answer]);
    }
  }

  /** Waits before trying again: the whole mailbox when Microsoft said to slow down, else only this request. */
  async #wait(attempt: number, answers: readonly GraphAnswer[]): Promise<void> {
    const ms = Math.max(...answers.map((answer) => backoffMs(attempt, answer.retryAfter ?? null, this.now())));
    if (answers.some((answer) => answer.status === 429 || answer.status === 509)) this.#options.slots.pause(ms);
    else await this.sleep(ms);
  }

  /**
   * A request to the address an upload session gave. The address carries its own token, so ours isn't sent there, and it
   * is a secret itself: it is never put in an error. Not tried again here, since only the caller knows what is safe.
   */
  async upload(method: "PUT" | "DELETE", address: string, headers: Record<string, string> = {}, body?: Uint8Array): Promise<GraphAnswer> {
    const { fetch, slots, timeoutMs } = this.#options;
    try {
      return await slots.run(1, async () => {
        const response = await fetch(address, {
          method,
          headers,
          signal: AbortSignal.timeout(Math.max(timeoutMs, SLOW_MS)),
          ...(body && { body: body as Uint8Array<ArrayBuffer> }),
        });
        return { status: response.status, body: await failureOf(response), retryAfter: response.headers.get("retry-after") };
      });
    } catch (error) {
      throw new GraphUnreachable(`Couldn't reach Microsoft: ${reasonOf(error)}.`);
    }
  }

  #tellTime(date: string | null): void {
    const at = date === null ? Number.NaN : Date.parse(date);
    if (Number.isNaN(at)) return;
    const offset = at - this.#options.clock.now();
    // The header counts whole seconds, and the answer took a while: a small difference is no difference.
    this.#offset = Math.abs(offset) < 5000 ? 0 : offset;
  }
}

export function isOk(answer: GraphAnswer): boolean {
  return answer.status >= 200 && answer.status < 300;
}

/** The codes of a refusal, the outer one first, then each more exact one inside it, as Microsoft nests them. */
export function codesOf(answer: GraphAnswer): string[] {
  const codes: string[] = [];
  let at = (answer.body as { error?: unknown } | undefined)?.error as Record<string, unknown> | undefined;
  for (let depth = 0; at && typeof at === "object" && depth < 8; depth++) {
    if (typeof at.code === "string" && /^[\w.-]{1,80}$/.test(at.code)) codes.push(at.code);
    at = (at.innerError ?? at.innererror) as Record<string, unknown> | undefined;
  }
  return codes;
}

export function errorOf(answer: GraphAnswer): GraphError {
  return new GraphError(answer.status, codesOf(answer));
}

/**
 * What a failure says of the message asked for: Outlook no longer has it (`gone`), or refuses it, and why. One that only
 * says Microsoft is busy is thrown, since it says nothing of the message: the whole call is tried again later.
 */
export function refusalOf(answer: GraphAnswer): "gone" | GraphError {
  if (answer.status === 404) return "gone";
  const error = errorOf(answer);
  if (BUSY.has(answer.status)) throw error;
  return error;
}

export function hasCode(source: { codes: readonly string[] } | GraphAnswer, ...wanted: string[]): boolean {
  const codes = "codes" in source ? source.codes : codesOf(source);
  return codes.some((code) => wanted.some((want) => want.toLowerCase() === code.toLowerCase()));
}

function wordsFor(status: number, codes: readonly string[]): string {
  if (hasCode({ codes }, "ErrorQuotaExceeded")) {
    return "This mailbox is full, so Microsoft can't say what changed in it. Make room in it (empty Deleted Items, say) and Usual Mail goes on by itself. (ErrorQuotaExceeded)";
  }
  if (status === 403 && hasCode({ codes }, "ErrorAccessDenied")) return "Microsoft doesn't let Usual Mail do this in the mailbox (ErrorAccessDenied).";
  if (status === 429) return "Microsoft asked Usual Mail to slow down for this mailbox. It is tried again later. (429)";
  return `Outlook answered ${[status, codes.at(-1)].filter(Boolean).join(", ")}.`;
}

function refusedToken(): MicrosoftTokenError {
  return new MicrosoftTokenError(
    "token_refused",
    "Microsoft refused this inbox's sign-in even after it was renewed. Sign in with Microsoft again to connect this inbox.",
  );
}

/** Why a connection failed, without what the platform's own words may hold (addresses, for an upload a secret). */
function reasonOf(error: unknown): string {
  const code = (error as { cause?: { code?: unknown } } | null)?.cause?.code;
  if (typeof code === "string" && /^[A-Z_]{1,40}$/.test(code)) return code;
  return (error as { name?: unknown } | null)?.name === "TimeoutError" ? "no answer in time" : "the connection broke off";
}

function headersOf(call: GraphCall): Record<string, string> {
  const type = call.mime !== undefined ? "text/plain" : call.json !== undefined ? "application/json" : undefined;
  return {
    prefer: ['IdType="ImmutableId"', ...(call.prefer ? [call.prefer] : [])].join(", "),
    ...(type && { "content-type": type }),
  };
}

function partOf(id: string, call: GraphCall): Record<string, unknown> {
  return { id, method: call.method, url: call.url, headers: headersOf(call), ...(call.json !== undefined && { body: call.json }) };
}

interface BatchAnswer {
  responses?: Array<{ id?: unknown; status?: unknown; headers?: Record<string, unknown>; body?: unknown }>;
}

/** A batch's answers by their request's id: they can come in any order. */
async function partsOf(response: Response): Promise<Map<string, GraphAnswer>> {
  const data = (await jsonOf(response)) as BatchAnswer | undefined;
  if (!Array.isArray(data?.responses)) throw new GraphDataError("Microsoft gave an answer that can't be read.");
  const parts = new Map<string, GraphAnswer>();
  for (const { id, status, headers, body } of data.responses) {
    if (typeof status !== "number") continue;
    const retryAfter = Object.entries(headers ?? {}).find(([name]) => name.toLowerCase() === "retry-after")?.[1];
    parts.set(String(id), { status, body, retryAfter: retryAfter === undefined ? null : String(retryAfter) });
  }
  return parts;
}

async function jsonOf(response: Response): Promise<unknown> {
  const text = await response.text();
  if (!text) return undefined;
  try {
    return JSON.parse(text) as unknown;
  } catch {
    throw new GraphDataError("Microsoft gave an answer that can't be read.");
  }
}

/** A refusal's JSON, or nothing when something on the way answered in another form. */
async function failureOf(response: Response): Promise<unknown> {
  const text = await response.text().catch(() => "");
  try {
    return JSON.parse(text) as unknown;
  } catch {
    return undefined;
  }
}

/** A query string with each value encoded; the names keep their "$" as Graph writes them. Undefined values are left out. */
export function queryOf(parameters: Record<string, string | number | undefined>): string {
  const parts = Object.entries(parameters).filter(([, value]) => value !== undefined).map(([name, value]) => `${name}=${encodeURIComponent(String(value))}`);
  return parts.length ? `?${parts.join("&")}` : "";
}

/** A text as OData writes it in a filter: in single quotes, each one inside doubled. */
export function literal(text: string): string {
  return `'${text.replace(/'/g, "''")}'`;
}

/** The part of a link Graph gave that comes after its address, so a token is never sent anywhere else. */
export function pathOf(link: unknown): string {
  if (typeof link !== "string" || !link.startsWith(`${GRAPH}/`)) throw new GraphDataError("Microsoft gave a link Usual Mail doesn't follow.");
  return link.slice(GRAPH.length);
}

export function messageUrl(id: string): string {
  return `/me/messages/${encodeURIComponent(id)}`;
}

/** The body whole, or `large` once more than `limit` bytes of it came; the rest isn't read. */
export async function readUpTo(response: Response, limit: number): Promise<Uint8Array | "large"> {
  if (!response.body) return new Uint8Array(0);
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) return chunks.length === 1 ? chunks[0]! : Buffer.concat(chunks, size);
    size += value.byteLength;
    if (size > limit) {
      await reader.cancel().catch(() => {});
      return "large";
    }
    chunks.push(value);
  }
}
