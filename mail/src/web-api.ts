/**
 * What the providers that talk to a web API (Gmail, Outlook) share: the `fetch` they are given, time that tests can
 * replace, how much runs at once, how long to wait before trying again, and what to say of a send whose outcome isn't
 * known.
 */

export type FetchLike = (input: string, init: RequestInit) => Promise<Response>;

export interface Clock {
  now(): number;
  sleep(ms: number): Promise<void>;
}

export const realClock: Clock = {
  now: () => Date.now(),
  sleep: (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
};

/** At most `size` tasks at once. */
export class Gate {
  readonly size: number;
  #active = 0;
  #waiting: (() => void)[] = [];

  constructor(size: number) {
    this.size = size;
  }

  async run<T>(task: () => Promise<T>): Promise<T> {
    // A finished task hands its slot straight to the next waiter, so no newcomer can slip in between.
    if (this.#active >= this.size) await new Promise<void>((resolve) => this.#waiting.push(resolve));
    else this.#active++;
    try {
      return await task();
    } finally {
      const next = this.#waiting.shift();
      if (next) next();
      else this.#active--;
    }
  }
}

/** Turns for messages and attachments, to share between providers: see `GmailProviderOptions.gate`. */
export interface MessageGate {
  readonly slots: number;
}

/** A gate of `slots` turns for every Gmail and Outlook provider given it. */
export function createGate(slots: number): MessageGate {
  const gate = new Gate(checkPositive(slots, "slots", true));
  return Object.assign(gate, { slots: gate.size });
}

/** The gate behind a `MessageGate`, which only `createGate` makes. */
export function gateOf(gate: MessageGate): Gate {
  if (!(gate instanceof Gate)) throw new Error("gate must come from createGate.");
  return gate;
}

export function checkPositive(value: number, name: string, integer = false): number {
  if (typeof value !== "number" || Number.isNaN(value) || value <= 0 || (integer && !Number.isInteger(value))) {
    throw new Error(`${name} must be a positive ${integer ? "whole number" : "number"}.`);
  }
  return value;
}

/** Exponential backoff from 1 s, doubling to 32 s, with up to a second of jitter; Retry-After wins when longer. */
export function backoffMs(attempt: number, retryAfter: string | null, now: number, random = Math.random): number {
  const base = Math.min(32_000, 1000 * 2 ** attempt) + Math.floor(random() * 1000);
  const hinted = retryAfterMs(retryAfter, now);
  return hinted !== undefined ? Math.max(base, Math.min(hinted, 5 * 60_000)) : base;
}

function retryAfterMs(value: string | null, now: number): number | undefined {
  if (!value) return undefined;
  const seconds = Number(value);
  if (Number.isFinite(seconds)) return Math.max(0, seconds * 1000);
  const at = Date.parse(value);
  return Number.isNaN(at) ? undefined : Math.max(0, at - now);
}

/** A send the provider may have taken although no good answer came: trying again could send the mail twice. */
export class SendUnsure extends Error {
  constructor(why: string) {
    super(`${why}, so this mail may have gone out. Check the Sent folder before sending it again.`);
    this.name = "SendUnsure";
  }
}

/** Errors of a connection that was never made, by the code Node's fetch gives: nothing was sent. */
const NEVER_CONNECTED = new Set(["ENOTFOUND", "EAI_AGAIN", "ECONNREFUSED", "ENETUNREACH", "EHOSTUNREACH", "UND_ERR_CONNECT_TIMEOUT"]);

export function neverConnected(error: unknown): boolean {
  const cause = (error as { cause?: { code?: unknown } } | null)?.cause?.code ?? (error as { code?: unknown } | null)?.code;
  return typeof cause === "string" && NEVER_CONNECTED.has(cause);
}
