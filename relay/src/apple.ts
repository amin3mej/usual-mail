// Apple's push service. Everything it is told: the phone's token, "New mail" for a phone that can't open the alert, and
// the sealed alert, which the app's notification extension opens.

import { base64Url, fromBase64 } from "./base64.ts";
import type { Phone } from "./ticket.ts";

export interface AppleSettings {
  /** Secret: the .p8 key's text, from the developer account that signs the app. */
  APNS_KEY: string;
  APNS_KEY_ID: string;
  APNS_TEAM_ID: string;
  /** The iPhone app's bundle id. */
  APNS_TOPIC: string;
}

/** What came of a send, in core's words (`RelaySent`). */
export interface Sent {
  result: "sent" | "gone" | "limited" | "failed";
  detail?: string;
}

const HOSTS: Record<Phone["environment"], string> = {
  development: "https://api.sandbox.push.apple.com",
  production: "https://api.push.apple.com",
};
/** Apple keeps trying a phone that is off for this long. */
const KEPT_SECONDS = 24 * 60 * 60;
/**
 * Apple refuses a provider token older than 60 minutes, and new ones that come faster than one every 20. The Worker runs
 * in many copies that don't know of each other, so all of theirs say the start of the same 40 minutes.
 */
const TOKEN_LASTS_MS = 40 * 60_000;
const TIMEOUT_MS = 8_000;
/** Apple's words for a phone it doesn't know any more, beside status 410. */
const GONE = ["BadDeviceToken", "DeviceTokenNotForTopic", "Unregistered"];

export class Apple {
  readonly #fetch: typeof fetch;
  readonly #now: () => number;
  /** The one since `at`, kept for as long as this copy of the Worker runs. */
  #token: { value: Promise<string>; at: number } | null = null;

  constructor(reach: typeof fetch, now: () => number) {
    this.#fetch = reach;
    this.#now = now;
  }

  /** Throws when the .p8 key can't be used. */
  async check(settings: AppleSettings): Promise<void> {
    await this.#providerToken(settings);
  }

  async send(settings: AppleSettings, phone: Phone, alert: { sealed: string; collapse?: string }): Promise<Sent> {
    const authorization = `bearer ${await this.#providerToken(settings)}`;
    let response: Response;
    try {
      response = await this.#fetch(`${HOSTS[phone.environment]}/3/device/${phone.token}`, {
        method: "POST",
        headers: {
          authorization,
          "apns-topic": settings.APNS_TOPIC,
          "apns-push-type": "alert",
          "apns-priority": "10",
          "apns-expiration": String(Math.floor(this.#now() / 1000) + KEPT_SECONDS),
          ...(alert.collapse !== undefined && { "apns-collapse-id": alert.collapse }),
        },
        // `mutable-content` lets the app's extension put the opened alert in place of these words.
        body: JSON.stringify({ aps: { alert: { title: "New mail" }, sound: "default", "mutable-content": 1 }, sealed: alert.sealed }),
        signal: AbortSignal.timeout(TIMEOUT_MS),
      });
    } catch {
      return { result: "failed", detail: "Apple's push service couldn't be reached" };
    }
    if (response.ok) return { result: "sent" };
    const said = (await response.json().catch(() => null)) as { reason?: unknown } | null;
    const reason = typeof said?.reason === "string" ? said.reason.slice(0, 60) : "";
    if (response.status === 410 || GONE.includes(reason)) return { result: "gone" };
    if (reason === "ExpiredProviderToken" || reason === "InvalidProviderToken") this.#token = null;
    // Only Apple's own words: they name the key or the topic at most, never the phone.
    console.error(`Apple answered ${response.status} ${reason}`);
    return { result: response.status === 429 ? "limited" : "failed", detail: `Apple answered ${response.status}${reason && ` (${reason})`}` };
  }

  #providerToken(settings: AppleSettings): Promise<string> {
    const now = this.#now();
    const at = now - (now % TOKEN_LASTS_MS);
    if (this.#token?.at !== at) {
      const value = signToken(settings, at);
      this.#token = { value, at };
      value.catch(() => (this.#token = null));
    }
    return this.#token.value;
  }
}

/** The JWT that says the app's maker is asking: ES256, signed with the .p8 key. */
async function signToken({ APNS_KEY, APNS_KEY_ID, APNS_TEAM_ID }: AppleSettings, at: number): Promise<string> {
  const der = fromBase64((APNS_KEY ?? "").replace(/-----[^-]+-----/g, "").replace(/\s+/g, ""));
  if (!der?.length) throw new Error("APNS_KEY isn't a .p8 key");
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"])
    .catch(() => { throw new Error("APNS_KEY isn't a .p8 key"); });
  const encoder = new TextEncoder();
  const part = (value: object) => base64Url(encoder.encode(JSON.stringify(value)));
  const words = `${part({ alg: "ES256", kid: APNS_KEY_ID })}.${part({ iss: APNS_TEAM_ID, iat: Math.floor(at / 1000) })}`;
  const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, encoder.encode(words));
  return `${words}.${base64Url(new Uint8Array(signature))}`;
}
