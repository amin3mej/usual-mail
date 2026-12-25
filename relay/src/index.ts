// Usual Mail's relay (docs/contract-alerts.md, "Reaching an iPhone"): hands alerts from a person's own server to Apple's
// push service, which takes them only from the app's maker. It can't read them: the server seals each one with a key only
// the phone has. It keeps nothing: the phone's address at Apple is in the ticket the phone gave its server, sealed with
// this relay's own key.

import { Apple, type AppleSettings } from "./apple.ts";
import { clientKey, readJson, Refusal, WORKERS, type RateLimit } from "./requests.ts";
import { openTicket, sealTicket, type Phone } from "./ticket.ts";

export interface Env extends AppleSettings {
  /** Secret: 32 random bytes in base64. Tickets are sealed with it; a new one refuses every ticket given before. */
  TICKET_KEY: string;
  /** Tickets, by the address that asks. */
  TICKETS: RateLimit;
  /** Sends, by the address that asks, unless it is the one every Worker shares. */
  SENDERS: RateLimit;
  /** Sends, by the phone they are for. */
  PHONES: RateLimit;
}

/** The most a sealed alert may weigh, in characters of base64: Apple takes 4 KB in all (core's `SEALED_ALERT_MAX`). */
const SEALED_MAX = 3_000;

export interface RelayOptions {
  /** How Apple is reached, for tests. */
  fetch?: typeof fetch;
  now?: () => number;
}

export function createRelay({ fetch: reach = (input, init) => fetch(input, init), now = Date.now }: RelayOptions = {}) {
  const apple = new Apple(reach, now);

  async function ticket(request: Request, env: Env): Promise<Response> {
    if (!(await env.TICKETS.limit({ key: clientKey(request) })).success) throw new Refusal(429, "Too many requests. Try again in a minute.");
    const { token, environment } = await readJson(request);
    if (typeof token !== "string" || !/^[0-9a-f]{64,200}$/i.test(token)) throw new Refusal(400, "`token` is the device token from Apple, in hexadecimal.");
    if (environment !== "development" && environment !== "production") throw new Refusal(400, "`environment` is development or production.");
    const phone: Phone = { token: token.toLowerCase(), environment };
    return json(await sealTicket(phone, env.TICKET_KEY, now()));
  }

  /** What came of it is `result`, in core's words (`RelaySent`); a status other than 200 is a request that makes no sense. */
  async function send(request: Request, env: Env): Promise<Response> {
    // Servers on Cloudflare share one address, so a count of it would have them wait for each other. What they send still
    // counts by the phone.
    const from = clientKey(request);
    if (from !== WORKERS && !(await env.SENDERS.limit({ key: from })).success) return json({ result: "limited" }, 429);
    const { ticket, sealed, collapse } = await readJson(request);
    if (typeof ticket !== "string" || ticket.length > 1_000) throw new Refusal(400, "`ticket` is what `/v1/tickets` answered.");
    if (typeof sealed !== "string" || sealed.length > SEALED_MAX || !/^[A-Za-z0-9+/]+={0,2}$/.test(sealed)) {
      throw new Refusal(400, `\`sealed\` is at most ${SEALED_MAX} characters of base64.`);
    }
    if (collapse !== undefined && (typeof collapse !== "string" || !/^[0-9a-f]{1,64}$/.test(collapse))) {
      throw new Refusal(400, "`collapse` is at most 64 hexadecimal digits.");
    }
    const phone = await openTicket(ticket, env.TICKET_KEY, now());
    if (!phone) return json({ result: "refused", detail: "This relay didn't give this ticket, or it has expired" });
    if (!(await env.PHONES.limit({ key: phone.token })).success) return json({ result: "limited" }, 429);
    return json(await apple.send(env, phone, { sealed, ...(collapse !== undefined && { collapse }) }));
  }

  /** Whether everything it needs is set and both keys can be used, so a deployment is checked without sending an alert. */
  async function health(env: Env): Promise<Response> {
    const missing = (["APNS_KEY", "APNS_KEY_ID", "APNS_TEAM_ID", "APNS_TOPIC", "TICKET_KEY"] as const).filter((name) => !env[name]);
    if (missing.length) return json({ ok: false, missing }, 503);
    try {
      await Promise.all([apple.check(env), sealTicket({ token: "", environment: "production" }, env.TICKET_KEY, now())]);
      return json({ ok: true });
    } catch (error) {
      return json({ ok: false, detail: error instanceof Error ? error.message : String(error) }, 503);
    }
  }

  return {
    async fetch(request: Request, env: Env): Promise<Response> {
      const { pathname } = new URL(request.url);
      const asked = `${request.method} ${pathname}`;
      try {
        if (asked === "POST /v1/tickets") return await ticket(request, env);
        if (asked === "POST /v1/send") return await send(request, env);
        if (asked === "GET /healthz") return await health(env);
        return json({ error: "Not found." }, 404);
      } catch (error) {
        if (error instanceof Refusal) return json({ error: error.message }, error.status);
        console.error("The relay failed:", error instanceof Error ? error.message : String(error));
        return json({ error: "Something went wrong in the relay." }, 500);
      }
    },
  };
}

function json(value: unknown, status = 200): Response {
  return new Response(JSON.stringify(value), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
}

export default createRelay();
