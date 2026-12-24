/**
 * Access tokens for Microsoft Graph, from the refresh token of the host's own app registration (Microsoft's v2.0 token
 * endpoint). Microsoft gives a new refresh token with every refresh and asks that the one before be thrown away, so
 * each new one is handed to the server to keep before the access token that came with it is used. What Microsoft
 * documents of this is listed with its pages in docs/agents/mail-outlook.md.
 */
import { MICROSOFT_SCOPES, SIGN_IN_REFUSED, type OutlookCredentials } from "@usualmail/core";
import { backoffMs, type Clock, type FetchLike } from "../web-api.ts";

export function tokenUrl(tenant: string): string {
  return `https://login.microsoftonline.com/${tenant}/oauth2/v2.0/token`;
}

/**
 * Who has to act when Microsoft refuses the sign-in: the person signs in again (`token_refused`), the host mends the
 * app registration (`client_refused`), or an administrator of the mailbox's organisation allows it (`admin_approval`).
 */
export type TokenRefusal = "token_refused" | "client_refused" | "admin_approval";

/** Microsoft refused the sign-in itself. Named so the server asks for a new one (core's `SIGN_IN_REFUSED`). */
export class MicrosoftTokenError extends Error {
  readonly kind: TokenRefusal;

  constructor(kind: TokenRefusal, message: string) {
    super(message);
    this.name = SIGN_IN_REFUSED;
    this.kind = kind;
  }
}

/** The token endpoint couldn't be reached, or failed for a reason that isn't known to last. */
export class MicrosoftTokenUnavailable extends Error {
  constructor(message: string) {
    super(message);
    this.name = "MicrosoftTokenUnavailable";
  }
}

export interface TokenKeeperOptions {
  fetch: FetchLike;
  clock: Clock;
  maxRetries: number;
  timeoutMs: number;
  onRefreshToken?: ((refreshToken: string) => void | Promise<void>) | undefined;
}

interface TokenAnswer {
  access_token?: unknown;
  expires_in?: unknown;
  refresh_token?: unknown;
  error?: unknown;
  error_description?: unknown;
  error_codes?: unknown;
}

export class TokenKeeper {
  readonly #credentials: OutlookCredentials & { tenant: string };
  readonly #options: TokenKeeperOptions;
  #refreshToken: string;
  /** The newest refresh token hasn't been kept by the server yet. */
  #unkept = false;
  #access: { value: string; expiresAt: number } | undefined;
  #refreshing: Promise<string> | undefined;

  constructor(credentials: OutlookCredentials & { tenant: string }, options: TokenKeeperOptions) {
    this.#credentials = credentials;
    this.#options = options;
    this.#refreshToken = credentials.refreshToken;
  }

  /** A valid access token: a new one when it is missing or about to run out, or when Graph refused `refused`. */
  accessToken(refused?: string): Promise<string> {
    if (this.#refreshing) return this.#refreshing;
    const held = this.#access;
    if (held && held.value !== refused && !this.#unkept && held.expiresAt - 60_000 > this.#options.clock.now()) return Promise.resolve(held.value);
    this.#refreshing = this.#renew(refused).finally(() => {
      this.#refreshing = undefined;
    });
    return this.#refreshing;
  }

  async #renew(refused: string | undefined): Promise<string> {
    const held = this.#access;
    if (!held || held.value === refused || held.expiresAt - 60_000 <= this.#options.clock.now()) await this.#refresh();
    if (this.#unkept) {
      try {
        await this.#options.onRefreshToken?.(this.#refreshToken);
      } catch {
        // Not passed on as it came: the words of a store that failed can hold what it was asked to store.
        throw new Error(
          "The server couldn't keep the new sign-in Microsoft gave it for this inbox, so nothing was done with it. The next try hands it over again.",
        );
      }
      this.#unkept = false;
    }
    return this.#access!.value;
  }

  async #refresh(): Promise<void> {
    const { clientId, clientSecret, tenant } = this.#credentials;
    const body = new URLSearchParams({
      client_id: clientId,
      grant_type: "refresh_token",
      refresh_token: this.#refreshToken,
      scope: MICROSOFT_SCOPES.join(" "),
      ...(clientSecret && { client_secret: clientSecret }),
    }).toString();
    const { clock, maxRetries } = this.#options;
    for (let attempt = 0; ; attempt++) {
      let response: Response;
      let answer: TokenAnswer;
      try {
        response = await this.#options.fetch(tokenUrl(tenant), {
          method: "POST",
          headers: { "content-type": "application/x-www-form-urlencoded" },
          body,
          signal: AbortSignal.timeout(this.#options.timeoutMs),
        });
        answer = await answerOf(response);
      } catch {
        if (attempt >= maxRetries) throw new MicrosoftTokenUnavailable("Couldn't reach Microsoft to renew this inbox's sign-in.");
        await clock.sleep(backoffMs(attempt, null, clock.now()));
        continue;
      }
      if (response.ok && typeof answer.access_token === "string" && answer.access_token) {
        const seconds = Number(answer.expires_in);
        this.#access = { value: answer.access_token, expiresAt: clock.now() + (Number.isFinite(seconds) && seconds > 0 ? seconds : 3600) * 1000 };
        if (typeof answer.refresh_token === "string" && answer.refresh_token && answer.refresh_token !== this.#refreshToken) {
          this.#refreshToken = answer.refresh_token;
          this.#unkept = true;
        }
        return;
      }
      const mayPass = response.status === 429 || response.status >= 500 || answer.error === "temporarily_unavailable";
      if (mayPass && attempt < maxRetries) {
        await clock.sleep(backoffMs(attempt, response.headers.get("retry-after"), clock.now()));
        continue;
      }
      throw refusal(response.status, answer, mayPass);
    }
  }
}

async function answerOf(response: Response): Promise<TokenAnswer> {
  const text = await response.text();
  try {
    const data = JSON.parse(text) as TokenAnswer | null;
    return data && typeof data === "object" ? data : {};
  } catch {
    return {};
  }
}

/** Microsoft's own number for a refusal ("AADSTS70008"), which it asks to be used for finding out more, not to decide. */
function numberOf(answer: TokenAnswer): number | undefined {
  const first = Array.isArray(answer.error_codes) ? answer.error_codes[0] : undefined;
  if (Number.isInteger(first)) return first as number;
  const said = typeof answer.error_description === "string" ? /AADSTS(\d{3,9})/.exec(answer.error_description)?.[1] : undefined;
  return said === undefined ? undefined : Number(said);
}

/** Refusals only an administrator of the organisation can lift: the app isn't approved, or this person may not use it. */
const APPROVAL = new Set([90094, 50105]);
/** Refusals by the organisation's sign-in rules (Conditional Access, a device it doesn't manage, a risk it saw). */
const RULES = new Set([53000, 53001, 53002, 53003, 53011]);
/** Refusals about the app registration or the tenant it is asked in, whatever `error` says of them. */
const CLIENT = new Set([700016, 90002, 50194, 7000112, 7000215, 7000218, 7000222, 70001, 700025]);
/** Errors after which only a new sign-in helps (Microsoft's list for the refresh request). */
const SIGN_IN = new Set(["invalid_grant", "interaction_required", "consent_required", "login_required"]);

/**
 * What a refusal becomes. `error` decides, as Microsoft asks; its number only picks the words, and tells an
 * administrator's part from the person's and the host's. Only our own words and that number are passed on.
 */
function refusal(status: number, answer: TokenAnswer, mayPass: boolean): Error {
  const error = typeof answer.error === "string" && /^[a-z_]{1,40}$/.test(answer.error) ? answer.error : undefined;
  const number = numberOf(answer);
  const code = number === undefined ? error ?? `status ${status}` : `AADSTS${number}`;
  if (mayPass) return new MicrosoftTokenUnavailable(`Microsoft couldn't renew this inbox's sign-in just now (${code}).`);
  const client = error === "invalid_client" || error === "unauthorized_client" || (number !== undefined && CLIENT.has(number));
  if (client) {
    return new MicrosoftTokenError(
      "client_refused",
      `Microsoft refused the app registration (${code}). Check its application id, its secret (which runs out) and its tenant.`,
    );
  }
  if (number !== undefined && APPROVAL.has(number)) {
    return new MicrosoftTokenError(
      "admin_approval",
      `This mailbox's organisation hasn't allowed Usual Mail. An administrator of the organisation has to approve the app; then sign in with Microsoft again. (${code})`,
    );
  }
  if (number !== undefined && RULES.has(number)) {
    return new MicrosoftTokenError(
      "admin_approval",
      `This mailbox's organisation has sign-in rules that keep Usual Mail out. Ask an administrator of the organisation to allow it; then sign in with Microsoft again. (${code})`,
    );
  }
  if (error !== undefined && SIGN_IN.has(error)) {
    return new MicrosoftTokenError("token_refused", `${tokenWords(number)} Sign in with Microsoft again to connect this inbox. (${code})`);
  }
  return new MicrosoftTokenUnavailable(`Microsoft refused to renew this inbox's sign-in (${code}).`);
}

function tokenWords(number: number | undefined): string {
  switch (number) {
    case 65001:
    case 65004:
      return "Microsoft says this account hasn't allowed Usual Mail, or has taken that back.";
    case 50074:
    case 50076:
    case 50079:
    case 53004:
      return "Microsoft wants a second step for this account's sign-in.";
    case 50057:
      return "This Microsoft account is turned off.";
    case 50055:
    case 50144:
      return "This account's password has run out.";
    case 50173:
      return "Microsoft has taken this inbox's sign-in back, as it does when the password is changed.";
    default:
      return "Microsoft no longer accepts this inbox's sign-in: it ran out or was taken back.";
  }
}
