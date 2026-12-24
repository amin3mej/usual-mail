// An assistant that signs in, for the tests (docs/contract-agents.md, "Connecting an assistant"): the document its maker
// publishes, the proof key it keeps to itself, and what it asks, as Claude and ChatGPT do. Nothing is fetched.

import type { AgentLevels, AgentSignInAnswer, AgentSignInDone, Caller, Id } from "@usualmail/core";
import { base64url } from "../src/util.ts";
import type { TokenAnswer } from "../src/oauth/tokens.ts";
import type { TestServer } from "./helpers.ts";

export const ORIGIN = "https://mail.example";
export const CLIENT = "https://assistant.example/oauth/client.json";
export const BACK = "https://assistant.example/oauth/callback";
/** An app on the person's own computer, which listens on any port. */
export const DESK_CLIENT = "https://desk.example/client.json";
export const DESK_BACK = "http://localhost/callback";

export const document = (id: string, name: string, redirects: readonly string[], rest: object = {}) => ({
  client_id: id, client_name: name, redirect_uris: redirects, token_endpoint_auth_method: "none", ...rest,
});

/** What is published where: a document, bytes as they are, or an error for one that can't be read. */
export type Published = Record<string, object | Uint8Array | Error>;

/** Puts the server at `origin` and these documents on its web. Answers with every address it reads, in order. */
export function onTheWeb(t: TestServer, published: Published = {}, origin: string | null = ORIGIN): string[] {
  const read: string[] = [];
  const web: Published = { [CLIENT]: document(CLIENT, "Assistant", [BACK]), [DESK_CLIENT]: document(DESK_CLIENT, "Desk", [DESK_BACK]), ...published };
  t.host.requestOrigin = () => origin;
  t.host.webDocument = async (url) => {
    read.push(url);
    const found = web[url];
    if (!found) throw new Error("the site answered 404");
    if (found instanceof Error) throw found;
    return found instanceof Uint8Array ? found : new TextEncoder().encode(JSON.stringify(found));
  };
  return read;
}

/** The app's proof key: what it keeps, and the hash it sends. */
export async function proofKey(seed = "one"): Promise<{ verifier: string; challenge: string }> {
  const verifier = `verifier-${seed}-`.padEnd(43, "x");
  return { verifier, challenge: base64url(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier)))) };
}

/** An authorization request as an app sends it. */
export async function query(rest: Record<string, string | undefined> = {}): Promise<Record<string, string>> {
  const all: Record<string, string | undefined> = {
    response_type: "code", client_id: CLIENT, redirect_uri: BACK, state: "state-1", code_challenge: (await proofKey()).challenge, code_challenge_method: "S256",
    resource: `${ORIGIN}/mcp`, ...rest,
  };
  return Object.fromEntries(Object.entries(all).filter((entry): entry is [string, string] => entry[1] !== undefined));
}

export interface Allowing {
  levels: AgentLevels;
  name?: string;
  replaces?: Id;
  query?: Record<string, string | undefined>;
}

/** The person allows it; answers with the code the app gets. */
export async function allow(t: TestServer, { levels, name = "Assistant", replaces, query: rest }: Allowing): Promise<string> {
  const said = { allow: true, name, levels, ...(replaces && { replaces }) } as AgentSignInAnswer;
  const done = await t.server.answerAgentSignIn(t.person, { query: await query(rest) }, said);
  return codeIn(done);
}

export function codeIn(done: AgentSignInDone): string {
  const code = new URL(done.redirect).searchParams.get("code");
  if (!code) throw new Error(`No code in ${done.redirect}`);
  return code;
}

export const form = (fields: Record<string, string | undefined>): URLSearchParams =>
  new URLSearchParams(Object.entries(fields).filter((entry): entry is [string, string] => entry[1] !== undefined));

/** The app's request for its first tokens. */
export async function codeForm(code: string, rest: Record<string, string | undefined> = {}): Promise<URLSearchParams> {
  return form({ grant_type: "authorization_code", code, client_id: CLIENT, redirect_uri: BACK, code_verifier: (await proofKey()).verifier, ...rest });
}

export const refreshForm = (token: string, rest: Record<string, string | undefined> = {}): URLSearchParams =>
  form({ grant_type: "refresh_token", refresh_token: token, client_id: CLIENT, ...rest });

/** An assistant from its request to its first tokens. */
export async function signedIn(t: TestServer, allowing: Allowing): Promise<TokenAnswer & { id: string; caller: Caller }> {
  const app = allowing.query?.client_id ?? CLIENT;
  const back = allowing.query?.redirect_uri ?? BACK;
  const tokens = await t.server.tradeAgentToken(await codeForm(await allow(t, allowing), { client_id: app, redirect_uri: back }));
  const caller = (await t.server.authenticateConnector(tokens.access_token))!;
  return { ...tokens, caller, id: (caller.actor as { agentId: string }).agentId };
}
