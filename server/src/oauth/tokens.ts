// A signed-in assistant's tokens (docs/contract-agents.md, "Connecting an assistant"): its code traded for the first two,
// a refresh token traded for the next, and who an access token stands for. Only hashes are kept. They work for the chat
// connector and nothing else: REST and the dashboard know no token but a device's own (`TOKEN_PREFIX`).
//
// A refresh token goes on working until one it was traded for is used, since an answer can be lost on its way; then it is
// ended, and so are the others it was traded for. One that was ended and comes back means that two hold what one was given:
// the connection ends. Only tokens traded within a minute of the first are taken as one app asking twice at the same time,
// and leave each other be.

import type { AgentLevels, Caller } from "@usualmail/core";
import { and, eq, isNotNull, isNull, lte, notInArray, sql } from "drizzle-orm";
import type { BatchItem } from "drizzle-orm/batch";
import { agentCodes, agentTokens, devices, inboxes, type AgentTokenRow } from "../db/index.ts";
import { callerOf, noteSeen, openInboxes } from "../service/agents.ts";
import type { Ctx } from "../service/context.ts";
import { runBatch } from "../service/store.ts";
import { base64url, sha256 } from "../util.ts";
import { connectorAt, signInOrigin } from "./sign-in.ts";

export const ACCESS_PREFIX = "uma_";
export const REFRESH_PREFIX = "umr_";
export const ACCESS_TTL_MS = 60 * 60_000;
export const REFRESH_TTL_MS = 90 * 24 * 60 * 60_000;
/** Refresh tokens traded for the same one within this long of the first are one app's, asking twice at once. */
const TWICE_AT_ONCE_MS = 60_000;

/** OAuth's own names for what is wrong with a token request (RFC 6749, 5.2; RFC 8707). */
export type TokenError = "invalid_request" | "invalid_grant" | "invalid_target" | "unsupported_grant_type";

export class TokenRefused extends Error {
  readonly code: TokenError;

  constructor(code: TokenError, message: string) {
    super(message);
    this.code = code;
  }
}

/** The token endpoint's answer (RFC 6749, 5.1). */
export interface TokenAnswer {
  access_token: string;
  token_type: "Bearer";
  expires_in: number;
  refresh_token: string;
}

/** `POST /oauth/token`. Needs no caller: the code, or the refresh token, is the credential. Under the lock. */
export async function tradeToken(ctx: Ctx, form: URLSearchParams): Promise<TokenAnswer> {
  const origin = signInOrigin(ctx);
  if (!origin) throw new TokenRefused("invalid_request", "No assistant can sign in at this address");
  const resource = form.get("resource");
  if (resource !== null && resource !== connectorAt(origin)) throw new TokenRefused("invalid_target", "This server gives tokens for its own connector only");
  switch (form.get("grant_type")) {
    case "authorization_code":
      return tradeCode(ctx, form, resource);
    case "refresh_token":
      return tradeRefresh(ctx, form);
    default:
      throw new TokenRefused("unsupported_grant_type", "This server takes authorization_code and refresh_token");
  }
}

async function tradeCode(ctx: Ctx, form: URLSearchParams, resource: string | null): Promise<TokenAnswer> {
  const code = needed(form, "code");
  const app = needed(form, "client_id");
  const verifier = needed(form, "code_verifier");
  const now = ctx.now();
  const codeHash = await sha256(code);
  const row = await ctx.db.select().from(agentCodes).where(eq(agentCodes.codeHash, codeHash)).get();
  const redirectUri = form.get("redirect_uri");
  const theirs = row && row.expiresAt > now && row.app === app && (redirectUri === null || redirectUri === row.redirectUri)
    && (await challengeOf(verifier)) === row.challenge;
  if (!theirs) throw new TokenRefused("invalid_grant", "This code is wrong or has run out, or it was given to another app");
  // Only now: a code alone, seen in an address on its way, ends nothing. With its proof key too, somebody holds both.
  if (row.agentId) {
    await endConnection(ctx, row.agentId, "its code was used a second time");
    throw new TokenRefused("invalid_grant", "This code was used before");
  }
  if (resource !== null && resource !== row.resource) throw new TokenRefused("invalid_target", "This code was given for another address");

  const known = new Set((await ctx.db.select({ id: inboxes.id }).from(inboxes)).map((inbox) => inbox.id));
  const levels: AgentLevels = Object.fromEntries(Object.entries(row.levels).filter(([id]) => known.has(id)));
  const id = ctx.id("dev");
  const opening = await openInboxes(ctx, Object.keys(levels), id);
  const pair = await newPair(ctx, id, null);
  await runBatch(ctx, [
    ctx.db.insert(devices).values({
      id,
      name: row.name,
      kind: "agent",
      inboxIds: Object.keys(levels),
      levels,
      app,
      // Its tokens are in `agentTokens`: no token hashes to this.
      tokenHash: `oauth:${id}`,
      createdAt: now,
      lastSeenAt: null,
      revokedAt: null,
      push: null,
    }),
    ctx.db.update(agentCodes).set({ agentId: id }).where(eq(agentCodes.codeHash, codeHash)),
    ...pair.statements,
    ...(row.replaces ? endStatements(ctx, row.replaces) : []),
    ...opening.statements,
  ]);
  await opening.announce();
  return pair.answer;
}

async function tradeRefresh(ctx: Ctx, form: URLSearchParams): Promise<TokenAnswer> {
  const hash = await sha256(needed(form, "refresh_token"));
  const app = form.get("client_id");
  const now = ctx.now();
  const found = await ctx.db.select({ token: agentTokens, agent: devices }).from(agentTokens)
    .innerJoin(devices, and(eq(devices.id, agentTokens.agentId), isNull(devices.revokedAt)))
    .where(and(eq(agentTokens.tokenHash, hash), eq(agentTokens.kind, "refresh"))).get();
  if (!found || found.token.expiresAt <= now || (app !== null && app !== found.agent.app)) {
    throw new TokenRefused("invalid_grant", "This refresh token is wrong or has run out, or the assistant was removed. A person can connect it again");
  }
  const { token, agent } = found;
  if (token.endedAt !== null) {
    await endConnection(ctx, agent.id, "a refresh token came back that a later one had ended");
    throw new TokenRefused("invalid_grant", "This refresh token was replaced and used again, so the connection has ended. A person can connect it again");
  }
  const pair = await newPair(ctx, agent.id, hash);
  await runBatch(ctx, [
    ...(token.parent ? await endBefore(ctx, token, token.parent) : []),
    ctx.db.delete(agentTokens).where(lte(agentTokens.expiresAt, now)),
    ...pair.statements,
  ]);
  return pair.answer;
}

/** `token` was used, so its answer arrived: the one it was traded for ends, and that one's others with it. */
async function endBefore(ctx: Ctx, token: AgentTokenRow, parent: string): Promise<BatchItem<"sqlite">[]> {
  const ofParent = and(eq(agentTokens.agentId, token.agentId), eq(agentTokens.kind, "refresh"), eq(agentTokens.parent, parent));
  const others = await ctx.db.select().from(agentTokens).where(ofParent);
  const together = Math.min(...others.map((one) => one.createdAt)) + TWICE_AT_ONCE_MS;
  const kept = others.filter((one) => one.tokenHash === token.tokenHash || (token.createdAt <= together && one.createdAt <= together));
  const end = { endedAt: ctx.now() };
  return [
    ctx.db.update(agentTokens).set(end).where(eq(agentTokens.tokenHash, parent)),
    ctx.db.update(agentTokens).set(end).where(and(ofParent, notInArray(agentTokens.tokenHash, kept.map((one) => one.tokenHash)))),
  ];
}

/** An hour's access token and the refresh token for the next. */
async function newPair(ctx: Ctx, agentId: string, parent: string | null): Promise<{ answer: TokenAnswer; statements: BatchItem<"sqlite">[] }> {
  const now = ctx.now();
  const access = ACCESS_PREFIX + base64url(ctx.host.random.bytes(32));
  const refresh = REFRESH_PREFIX + base64url(ctx.host.random.bytes(32));
  const row = { agentId, parent, createdAt: now, endedAt: null };
  return {
    answer: { access_token: access, token_type: "Bearer", expires_in: ACCESS_TTL_MS / 1000, refresh_token: refresh },
    statements: [
      ctx.db.insert(agentTokens).values({ ...row, tokenHash: await sha256(access), kind: "access", expiresAt: now + ACCESS_TTL_MS }),
      ctx.db.insert(agentTokens).values({ ...row, tokenHash: await sha256(refresh), kind: "refresh", expiresAt: now + REFRESH_TTL_MS }),
    ],
  };
}

/**
 * `POST /oauth/revoke` (RFC 7009). A refresh token ends the whole connection; an access token only itself. One nobody
 * knows needs nothing done, and is answered as done.
 */
export async function revokeToken(ctx: Ctx, form: URLSearchParams): Promise<void> {
  const hash = await sha256(needed(form, "token"));
  const row = await ctx.db.select().from(agentTokens).where(eq(agentTokens.tokenHash, hash)).get();
  if (row?.kind === "refresh") await runBatch(ctx, endStatements(ctx, row.agentId));
  else if (row) await ctx.db.delete(agentTokens).where(eq(agentTokens.tokenHash, hash));
}

/** The agent an access token stands for, or null when it is unknown, has run out or its agent was removed. */
export async function authenticateAccess(ctx: Ctx, token: string): Promise<Caller | null> {
  const row = await ctx.db.select({ expiresAt: agentTokens.expiresAt, agent: devices }).from(agentTokens)
    .innerJoin(devices, and(eq(devices.id, agentTokens.agentId), isNull(devices.revokedAt)))
    .where(and(eq(agentTokens.tokenHash, await sha256(token)), eq(agentTokens.kind, "access"))).get();
  if (!row || row.expiresAt <= ctx.now()) return null;
  await noteSeen(ctx, row.agent);
  return callerOf(row.agent);
}

/** What removes an agent, for a batch: its tokens go with it. */
export function endStatements(ctx: Ctx, agentId: string): BatchItem<"sqlite">[] {
  return [
    ctx.db.update(devices).set({ revokedAt: ctx.now() }).where(eq(devices.id, agentId)),
    ctx.db.delete(agentTokens).where(eq(agentTokens.agentId, agentId)),
  ];
}

async function endConnection(ctx: Ctx, agentId: string, why: string): Promise<void> {
  await runBatch(ctx, endStatements(ctx, agentId));
  ctx.host.log.info(`An assistant's connection was ended, since ${why}. It has to be connected again.`);
}

/** Removes the assistants whose last token has run out, a refresh token's ninety days: no person, no way back. */
export async function endLapsed(ctx: Ctx): Promise<void> {
  const now = ctx.now();
  await ctx.db.update(devices).set({ revokedAt: now }).where(and(
    isNotNull(devices.app),
    isNull(devices.revokedAt),
    sql`NOT EXISTS (SELECT 1 FROM ${agentTokens} WHERE ${agentTokens.agentId} = ${devices.id} AND ${agentTokens.expiresAt} > ${now})`,
  ));
}

function needed(form: URLSearchParams, name: string): string {
  const value = form.get(name);
  if (!value) throw new TokenRefused("invalid_request", `${name} is missing`);
  return value;
}

/** PKCE's S256: the hash of the verifier the app kept to itself (RFC 7636, 4.6). */
async function challengeOf(verifier: string): Promise<string> {
  return base64url(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier))));
}
