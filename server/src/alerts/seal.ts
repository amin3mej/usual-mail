// Sealing an alert for one phone (docs/contract-alerts.md, "Reaching an iPhone"), so that neither the relay nor Apple can
// read it: AES-256-GCM with the key the app made, in the form CryptoKit opens (nonce, ciphertext and tag together).

import { SEALED_ALERT_MAX, type MailAlert } from "@usualmail/core";
import { toBase64 } from "../avatars/sites.ts";
import type { Random } from "../host.ts";

const NONCE_BYTES = 12;
const TAG_BYTES = 16;
/** The most the alert's JSON may weigh for its sealed base64 to stay within `SEALED_ALERT_MAX`. */
const PLAIN_MAX = Math.floor(SEALED_ALERT_MAX / 4) * 3 - NONCE_BYTES - TAG_BYTES;

/** How many code points `fitted` leaves of each text at least: three of them always fit. */
const SHORTEST = 20;

const encoder = new TextEncoder();

export async function sealAlert(alert: MailAlert, key: string, random: Random): Promise<string> {
  const nonce = random.bytes(NONCE_BYTES);
  const cryptoKey = await crypto.subtle.importKey("raw", keyBytes(key), "AES-GCM", false, ["encrypt"]);
  const sealed = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, cryptoKey, fitted(alert)));
  const combined = new Uint8Array(NONCE_BYTES + sealed.length);
  combined.set(nonce);
  combined.set(sealed, NONCE_BYTES);
  return toBase64(combined);
}

/**
 * What makes alerts about one thread replace each other on the phone: a hash made with the phone's key, so it tells the
 * relay and Apple nothing but that two are about the same thread.
 */
export async function collapseId(threadId: string, key: string): Promise<string> {
  const hmac = await crypto.subtle.importKey("raw", keyBytes(key), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mark = new Uint8Array(await crypto.subtle.sign("HMAC", hmac, encoder.encode(threadId)));
  return [...mark.subarray(0, 16)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

export function keyBytes(key: string): Uint8Array<ArrayBuffer> {
  return Uint8Array.from(atob(key), (character) => character.charCodeAt(0));
}

/** The alert as JSON; where characters of many bytes make it too large its body is cut, then its subtitle, then its title. */
function fitted(alert: MailAlert): Uint8Array<ArrayBuffer> {
  let kept = alert;
  let plain = encoder.encode(JSON.stringify(kept));
  for (const field of ["body", "subtitle", "title"] as const) {
    let text = [...(kept[field] ?? "")];
    while (plain.length > PLAIN_MAX && text.length > SHORTEST) {
      text = text.slice(0, Math.max(SHORTEST, Math.floor(text.length / 2)));
      kept = { ...kept, [field]: `${text.join("")}…` };
      plain = encoder.encode(JSON.stringify(kept));
    }
  }
  return plain;
}
