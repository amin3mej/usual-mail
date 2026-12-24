// Microsoft's sign-in for an app without a secret (OAuth 2.0's authorization code with PKCE, a "public client"), as
// Microsoft documents it (read 2026-12-24): the address that starts a sign-in, what Microsoft sends back, the code's
// exchange, and the page where an administrator allows the app for their organisation. Nothing here logs or returns a
// secret, nor passes on Microsoft's own words: only its number for a refusal ("AADSTS…").

import { MICROSOFT_SCOPES, type MicrosoftClient } from "@usualmail/core";

export type MicrosoftFetch = (input: string, init: RequestInit) => Promise<Response>;

export interface MicrosoftOptions {
  /** Where the person's browser signs in, instead of Microsoft: a development switch points it at a stand-in. */
  authority?: string;
  /** How Microsoft's token endpoint is reached. Tests send it to a fake. */
  fetch?: MicrosoftFetch;
}

const AUTHORITY = "https://login.microsoftonline.com";
const TIMEOUT_MS = 30_000;

/**
 * The address the person's browser opens. A reconnect names the inbox's address; a new inbox asks Microsoft to show
 * the account chooser, for people with several accounts.
 */
export function authorizationUrl(input: {
  authority?: string | undefined;
  client: Required<MicrosoftClient>;
  redirectUri: string;
  state: string;
  challenge: string;
  loginHint?: string | undefined;
}): string {
  const params = new URLSearchParams({
    client_id: input.client.clientId,
    response_type: "code",
    redirect_uri: input.redirectUri,
    response_mode: "query",
    scope: MICROSOFT_SCOPES.join(" "),
    state: input.state,
    code_challenge: input.challenge,
    code_challenge_method: "S256",
    ...(input.loginHint ? { login_hint: input.loginHint } : { prompt: "select_account" }),
  });
  return `${input.authority ?? AUTHORITY}/${input.client.tenant}/oauth2/v2.0/authorize?${params}`;
}

/**
 * Where an administrator allows the app for everyone in their organisation, or null where there is none: personal
 * accounts have no administrator. Microsoft takes no `common` here.
 */
export function adminConsentUrl(client: Required<MicrosoftClient>, redirectUri: string): string | null {
  if (client.tenant === "consumers") return null;
  const params = new URLSearchParams({
    client_id: client.clientId,
    scope: MICROSOFT_SCOPES.filter((scope) => scope !== "offline_access").map((scope) => `https://graph.microsoft.com/${scope}`).join(" "),
    redirect_uri: redirectUri,
  });
  return `${AUTHORITY}/${client.tenant === "common" ? "organizations" : client.tenant}/v2.0/adminconsent?${params}`;
}

/** Microsoft refused, or (`unreachable`) couldn't be asked. `error` is OAuth's word, `number` Microsoft's own. */
export class MicrosoftRefusal extends Error {
  readonly error: string | null;
  readonly number: number | null;
  readonly unreachable: boolean;

  constructor(error: string | null, number: number | null, unreachable = false) {
    super(unreachable ? "Microsoft couldn't be reached" : `Microsoft refused the sign-in (${code(error, number)})`);
    this.name = "MicrosoftRefusal";
    this.error = error;
    this.number = number;
    this.unreachable = unreachable;
  }
}

/** A refusal's short name for a person to look up: Microsoft's number, else OAuth's word. */
export function code(error: string | null, number: number | null): string {
  return number !== null ? `AADSTS${number}` : error ?? "no reason given";
}

/** What Microsoft said of a refusal, from its answer or from the address it sent the person back to. */
export function refusalFrom(error: unknown, description: unknown, codes?: unknown): MicrosoftRefusal {
  const word = typeof error === "string" && /^[a-z_]{1,40}$/.test(error) ? error : null;
  const first = Array.isArray(codes) ? codes[0] : undefined;
  const said = typeof description === "string" ? /AADSTS(\d{3,9})/.exec(description)?.[1] : undefined;
  return new MicrosoftRefusal(word, Number.isInteger(first) ? first as number : said === undefined ? null : Number(said));
}

/** Trades the code for tokens, with the verifier and the same redirect address: the refresh token, or null. */
export async function exchangeCode(
  fetch: MicrosoftFetch,
  input: { client: Required<MicrosoftClient>; redirectUri: string; code: string; verifier: string },
): Promise<string | null> {
  let response: Response;
  let answer: { refresh_token?: unknown; error?: unknown; error_description?: unknown; error_codes?: unknown };
  try {
    response = await fetch(`${AUTHORITY}/${input.client.tenant}/oauth2/v2.0/token`, {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        client_id: input.client.clientId,
        grant_type: "authorization_code",
        code: input.code,
        redirect_uri: input.redirectUri,
        code_verifier: input.verifier,
        scope: MICROSOFT_SCOPES.join(" "),
      }).toString(),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    answer = (await response.json().catch(() => null)) ?? {};
  } catch {
    throw new MicrosoftRefusal(null, null, true);
  }
  if (!response.ok) throw refusalFrom(answer.error, answer.error_description, answer.error_codes);
  return typeof answer.refresh_token === "string" && answer.refresh_token ? answer.refresh_token : null;
}
