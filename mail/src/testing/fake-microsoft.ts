/**
 * A fake of signing in with Microsoft for one app registration without a secret: the page where the person accepts, and
 * the token endpoint that trades its code, in front of one `FakeGraph` for each account. It checks what Microsoft
 * documents: the registration and its redirect addresses, a code's one use and short life, and the PKCE verifier.
 * `consent` is what the person does on the page.
 */
import { createHash, randomBytes } from "node:crypto";
import type { FetchLike } from "../web-api.ts";
import { FakeGraph, type FakeGraphOptions } from "./fake-graph/index.ts";

export const MICROSOFT_LOGIN = "https://login.microsoftonline.com";
const GRAPH = "https://graph.microsoft.com/";
/** A code lives for about a minute. */
const CODE_LIFETIME_MS = 60_000;

export interface FakeMicrosoftOptions {
  /** Whose accounts sign in: where the sign-in goes. Default `common`. */
  tenant?: string;
  /** Where the registration sends people back. Default: the address of the app that signs in with it. */
  redirectUris?: string[];
  now?: () => number;
}

/** What the person, or their organisation, does on Microsoft's page. */
export interface MicrosoftConsent {
  /** The account they choose. Default: the one the sign-in names, else the first. */
  account?: string;
  /** Microsoft sends them back with this refusal instead of a code. */
  refusal?: { error: string; number?: number };
  /** The token endpoint refuses their code with this. */
  tokenRefusal?: { error: string; number?: number };
  /** Whether Microsoft gives lasting access. Default true. */
  refreshToken?: boolean;
}

interface PendingCode {
  account: string;
  redirectUri: string;
  challenge: string;
  expiresAt: number;
}

export class FakeMicrosoft {
  readonly clientId = "00000000-aaaa-bbbb-cccc-111111111111";
  readonly tenant: string;
  readonly redirectUris: string[];
  /** The accounts, by address, each with its own mailbox. */
  readonly accounts = new Map<string, FakeGraph>();
  consent: MicrosoftConsent = {};
  /** Every query the sign-in page was opened with. */
  readonly authorizations: URLSearchParams[] = [];
  /** Every form that traded a code (they carry secrets; tests only). */
  readonly exchanges: URLSearchParams[] = [];
  readonly #codes = new Map<string, PendingCode>();
  readonly #now: () => number;

  constructor(options: FakeMicrosoftOptions = {}) {
    this.tenant = options.tenant ?? "common";
    this.redirectUris = options.redirectUris ?? [`msal${this.clientId}://auth`];
    this.#now = options.now ?? Date.now;
  }

  /** Adds an account with an empty mailbox. Its old refresh token stops with each new one, the harder case. */
  addAccount(address: string, options: Partial<FakeGraphOptions> = {}): FakeGraph {
    const graph = new FakeGraph({ address, publicClient: true, strictTokens: true, now: this.#now, ...(this.tenant !== "common" && { tenant: this.tenant }), ...options });
    this.accounts.set(address, graph);
    return graph;
  }

  account(address: string): FakeGraph {
    const found = this.accounts.get(address);
    if (!found) throw new Error(`No fake Microsoft account ${address}`);
    return found;
  }

  readonly fetch: FetchLike = async (input, init) => {
    const url = new URL(input);
    const accounts = [...this.accounts.values()];
    if (url.origin === MICROSOFT_LOGIN) {
      if (url.pathname === `/${this.tenant}/oauth2/v2.0/authorize`) return this.#authorize(url.searchParams);
      const form = new URLSearchParams(String(init.body ?? ""));
      if (form.get("grant_type") === "authorization_code") return this.#exchange(url.pathname, form);
      const token = form.get("refresh_token") ?? "";
      const owner = accounts.find((account) => account.tokens.given.includes(token)) ?? accounts[0];
      return owner ? owner.fetch(input, init) : refused("invalid_grant", 700082);
    }
    const authorization = new Headers(init.headers).get("authorization");
    // A token nobody holds: any account answers 401. An upload's address carries its own.
    const owner = input.startsWith(GRAPH) ? accounts.find((account) => account.tokens.accepts(authorization)) ?? accounts[0] : undefined;
    if (owner) return owner.fetch(input, init);
    for (const account of accounts) {
      const answer = await account.fetch(input, init);
      if (answer.status !== 404) return answer;
    }
    throw new TypeError("fetch failed");
  };

  #authorize(query: URLSearchParams): Response {
    this.authorizations.push(query);
    if (query.get("client_id") !== this.clientId) return page("AADSTS700016: Application with identifier was not found in the directory.");
    const redirectUri = query.get("redirect_uri") ?? "";
    if (!this.redirectUris.includes(redirectUri)) return page("AADSTS50011: The redirect URI specified in the request does not match the redirect URIs configured for the application.");
    if (query.get("response_type") !== "code" || query.get("code_challenge_method") !== "S256" || !query.get("code_challenge") || !query.get("scope")) return page("AADSTS900144: The request body must contain the parameters.");
    const back = new URL(redirectUri);
    const { account, refusal } = this.consent;
    if (refusal) {
      back.searchParams.set("error", refusal.error);
      back.searchParams.set("error_description", said(refusal.number));
    } else {
      const address = account ?? query.get("login_hint") ?? [...this.accounts.keys()][0]!;
      this.account(address);
      const code = `code-secret-${randomBytes(24).toString("base64url")}`;
      this.#codes.set(code, { account: address, redirectUri, challenge: query.get("code_challenge")!, expiresAt: this.#now() + CODE_LIFETIME_MS });
      back.searchParams.set("code", code);
      back.searchParams.set("session_state", randomBytes(8).toString("hex"));
    }
    back.searchParams.set("state", query.get("state") ?? "");
    return new Response(null, { status: 302, headers: { location: back.href } });
  }

  async #exchange(path: string, form: URLSearchParams): Promise<Response> {
    this.exchanges.push(form);
    const { tokenRefusal, refreshToken = true } = this.consent;
    if (tokenRefusal) return refused(tokenRefusal.error, tokenRefusal.number);
    if (path !== `/${this.tenant}/oauth2/v2.0/token`) return refused("invalid_request", 90002);
    if (form.get("client_id") !== this.clientId) return refused("unauthorized_client", 700016);
    if (form.has("client_secret")) return refused("invalid_client", 700025);
    const pending = this.#codes.get(form.get("code") ?? "");
    this.#codes.delete(form.get("code") ?? "");
    if (!pending) return refused("invalid_grant", 54005);
    if (pending.expiresAt <= this.#now()) return refused("invalid_grant", 70008);
    if (form.get("redirect_uri") !== pending.redirectUri) return refused("invalid_client", 50011);
    const challenge = createHash("sha256").update(form.get("code_verifier") ?? "").digest("base64url");
    if (challenge !== pending.challenge) return refused("invalid_grant", 501481);
    // The account's own endpoint gives the tokens, as for a refresh, so it knows them.
    const { tokens } = this.account(pending.account);
    const answer = tokens.answer(path, new URLSearchParams({ client_id: this.clientId, grant_type: "refresh_token", refresh_token: tokens.newest, scope: form.get("scope") ?? "" }));
    if (refreshToken || !answer.ok) return answer;
    const { refresh_token: _, ...rest } = await answer.json() as Record<string, unknown>;
    return Response.json(rest);
  }
}

function said(number: number | undefined): string {
  return `${number === undefined ? "" : `AADSTS${number}: `}microsoft-words-not-for-people Trace ID: 0000`;
}

function refused(error: string, number?: number): Response {
  return Response.json({ error, error_description: said(number), ...(number !== undefined && { error_codes: [number] }) }, { status: 400 });
}

/** Microsoft's own page about a sign-in it can't begin: nothing is sent back to the app. */
function page(words: string): Response {
  return new Response(`<!doctype html><title>Sign in to your account</title><p>${words}</p>`, { status: 200, headers: { "content-type": "text/html; charset=utf-8" } });
}
