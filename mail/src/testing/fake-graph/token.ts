/**
 * Microsoft's token endpoint for one app registration and one account: a new refresh token with every refresh, as
 * documented. The one before still works, unless `strict` says it doesn't, which is the harder case for a server that
 * didn't keep the new one.
 */
import { randomBytes } from "node:crypto";

export interface TokenOptions {
  clientId: string;
  clientSecret?: string | undefined;
  tenant: string;
  now: () => number;
  /** How long an access token lasts, in seconds. */
  lifetime: number;
  /** A refresh token no longer works once a newer one was given. */
  strict: boolean;
}

export interface Refusal {
  error: string;
  /** Microsoft's own number for it ("AADSTS…"). */
  number?: number;
  status?: number;
}

export class FakeTokens {
  readonly #options: TokenOptions;
  readonly #access = new Map<string, number>();
  /** Refresh tokens given so far, oldest first. */
  readonly given: string[] = [secret("refresh")];
  /** Every refresh is answered with this until it is cleared. */
  refusal: Refusal | undefined;

  constructor(options: TokenOptions) {
    this.#options = options;
  }

  get newest(): string {
    return this.given.at(-1)!;
  }

  accepts(authorization: string | null): boolean {
    const until = this.#access.get(authorization?.replace(/^Bearer /, "") ?? "");
    return until !== undefined && until > this.#options.now();
  }

  /** Access tokens given so far stop working, as when a password changes. */
  revokeAccess(): void {
    this.#access.clear();
  }

  answer(path: string, body: URLSearchParams): Response {
    const { clientId, clientSecret, tenant, lifetime, strict } = this.#options;
    if (this.refusal) return refused(this.refusal);
    if (path !== `/${tenant}/oauth2/v2.0/token`) return refused({ error: "invalid_request", number: 90002 });
    if (body.get("client_id") !== clientId) return refused({ error: "unauthorized_client", number: 700016 });
    if ((body.get("client_secret") ?? undefined) !== clientSecret) return refused({ error: "invalid_client", number: 7000215, status: 401 });
    const token = body.get("refresh_token") ?? "";
    const taken = strict ? token === this.newest : this.given.includes(token);
    if (body.get("grant_type") !== "refresh_token" || !taken) return refused({ error: "invalid_grant", number: 70008 });
    const access = secret("access");
    this.#access.set(access, this.#options.now() + lifetime * 1000);
    this.given.push(secret("refresh"));
    return Response.json({ token_type: "Bearer", scope: body.get("scope"), expires_in: lifetime, access_token: access, refresh_token: this.newest });
  }
}

function secret(kind: string): string {
  return `${kind}-secret-${randomBytes(24).toString("base64url")}`;
}

/** The words are Microsoft's own there; here they only carry something that mustn't be shown to anyone. */
function refused({ error, number, status = 400 }: Refusal): Response {
  return Response.json({
    error,
    error_description: `${number === undefined ? "" : `AADSTS${number}: `}microsoft-words-not-for-people Trace ID: 0000`,
    ...(number !== undefined && { error_codes: [number] }),
  }, { status });
}
