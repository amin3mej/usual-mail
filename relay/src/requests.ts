// Reading a request: who it comes from, how often, and no more of it than a send may hold.

/** Cloudflare's rate limiting binding: counted in each of its places, so a limit stops a flood, not a burst. */
export interface RateLimit {
  limit(options: { key: string }): Promise<{ success: boolean }>;
}

/** A request the relay doesn't answer, with why. */
export class Refusal extends Error {
  readonly status: number;

  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

/** A ticket, a sealed alert at its largest and a collapse id fit well within it. */
const BODY_MAX = 8 * 1024;

/** The body as a JSON object. It stops reading, and refuses, as soon as more than `BODY_MAX` arrives. */
export async function readJson(request: Request): Promise<Record<string, unknown>> {
  const chunks: Uint8Array[] = [];
  let size = 0;
  const reader = request.body?.getReader();
  while (reader) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > BODY_MAX) {
      await reader.cancel();
      throw new Refusal(413, "The request is too large.");
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(size);
  let at = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, at);
    at += chunk.byteLength;
  }
  let said: unknown;
  try {
    said = JSON.parse(new TextDecoder().decode(bytes));
  } catch {
    throw new Refusal(400, "Send JSON.");
  }
  if (typeof said !== "object" || said === null || Array.isArray(said)) throw new Refusal(400, "Send a JSON object.");
  return said as Record<string, unknown>;
}

/**
 * What a request from another site's Cloudflare Worker counts under. They all come from one address
 * (2a06:98c0:3600::103, Cloudflare's "HTTP headers" page), every server on Cloudflare among them.
 */
export const WORKERS = "2a06:98c0:3600:0::/64";

/** What a request counts under: its address, or for IPv6 its /64, which one household or server usually has whole. */
export function clientKey(request: Request): string {
  const address = request.headers.get("cf-connecting-ip") ?? "unknown";
  if (!address.includes(":")) return address;
  const [front = "", back] = address.toLowerCase().split("::");
  const groups = front ? front.split(":") : [];
  if (back !== undefined) {
    const last = back ? back.split(":") : [];
    groups.push(...Array<string>(Math.max(0, 8 - groups.length - last.length)).fill("0"), ...last);
  }
  return `${groups.slice(0, 4).map((group) => group.replace(/^0+(?=.)/, "")).join(":")}::/64`;
}
