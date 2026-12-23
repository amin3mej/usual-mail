// Tickets: a phone's address at Apple, sealed with the relay's own key, so the relay needs no list of phones. Only this
// relay can open one; whoever holds it can send that phone a sealed alert, and nothing else.

import { base64Url, fromBase64, fromBase64Url } from "./base64.ts";

export interface Phone {
  /** The device token Apple gave the app, in lower-case hexadecimal. */
  token: string;
  /** Which of Apple's two services knows it: `development` for a build signed for development. */
  environment: "development" | "production";
}

export const TICKET_LASTS_MS = 180 * 24 * 60 * 60_000;

/** The first byte, so a later form can be told from this one. */
const VERSION = 1;
const NONCE_BYTES = 12;
const TAG_BYTES = 16;

export async function sealTicket(phone: Phone, key: string, now: number): Promise<{ ticket: string; expiresAt: string }> {
  const until = now + TICKET_LASTS_MS;
  const nonce = crypto.getRandomValues(new Uint8Array(NONCE_BYTES));
  const plain = new TextEncoder().encode(JSON.stringify({ ...phone, until }));
  const sealed = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, await ticketKey(key), plain));
  const ticket = new Uint8Array(1 + NONCE_BYTES + sealed.length);
  ticket[0] = VERSION;
  ticket.set(nonce, 1);
  ticket.set(sealed, 1 + NONCE_BYTES);
  return { ticket: base64Url(ticket), expiresAt: new Date(until).toISOString() };
}

/** Null for one this relay didn't give, one that was changed, and one that has expired. */
export async function openTicket(ticket: string, key: string, now: number): Promise<Phone | null> {
  const bytes = fromBase64Url(ticket);
  if (!bytes || bytes[0] !== VERSION || bytes.length <= 1 + NONCE_BYTES + TAG_BYTES) return null;
  const opened = await crypto.subtle
    .decrypt({ name: "AES-GCM", iv: bytes.subarray(1, 1 + NONCE_BYTES) }, await ticketKey(key), bytes.subarray(1 + NONCE_BYTES))
    .catch(() => null);
  if (!opened) return null;
  const { token, environment, until } = JSON.parse(new TextDecoder().decode(opened)) as Phone & { until: number };
  return until > now ? { token, environment } : null;
}

async function ticketKey(key: string) {
  const bytes = fromBase64(key ?? "");
  if (bytes?.length !== 32) throw new Error("TICKET_KEY isn't 32 bytes in base64");
  return crypto.subtle.importKey("raw", bytes, "AES-GCM", false, ["encrypt", "decrypt"]);
}
