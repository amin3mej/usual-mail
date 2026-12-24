// An assistant asks to be connected, and a person answers (docs/contract-agents.md, "Connecting an assistant"): OAuth
// 2.1's authorization request, for the dashboard's page. Nothing in the request is trusted. Until the app's own document
// says where an answer may go, whatever is wrong is said on the page and nothing is sent anywhere. The answer is checked
// from the start again, since the page's form carries the request back.

import {
  AGENT_SIGN_IN_PATHS,
  ServiceError,
  type AgentsInfo,
  type AgentSignIn,
  type AgentSignInAnswer,
  type AgentSignInDone,
  type AgentSignInRequest,
  type Caller,
} from "@usualmail/core";
import { and, eq, isNull, lte } from "drizzle-orm";
import { agentCodes, devices, type DeviceRow } from "../db/index.ts";
import { requirePerson } from "../service/access.ts";
import { assertInboxes } from "../service/agents.ts";
import type { Ctx } from "../service/context.ts";
import { toDevice } from "../service/rows.ts";
import { AgentSignInAnswerSchema, AgentSignInRequestSchema, check } from "../service/schemas.ts";
import { runBatch } from "../service/store.ts";
import { base64url, sha256 } from "../util.ts";
import { readApp, returnsTo, type AppDocument } from "./app.ts";

/** What a code begins with, and how long it works. */
export const CODE_PREFIX = "umc_";
export const CODE_TTL_MS = 5 * 60_000;

/** The address assistants sign in at, as the request being answered reached the server, or null where they can't. */
export function signInOrigin(ctx: Ctx): string | null {
  return ctx.host.webDocument ? ctx.host.requestOrigin?.() ?? null : null;
}

/** The connector's address under one of the server's own, which its tokens are for. */
export const connectorAt = (origin: string): string => `${origin}${AGENT_SIGN_IN_PATHS.connector}`;

/** `ServerInfo.agents`: the public address when the host names one, since Claude and ChatGPT come from elsewhere. */
export function agentsInfo(ctx: Ctx): AgentsInfo {
  const origin = ctx.host.webDocument ? ctx.host.publicOrigin ?? signInOrigin(ctx) : null;
  return origin ? { connect: connectorAt(origin) } : {};
}

/** A request whose app and address were checked. */
interface Asked {
  origin: string;
  document: AppDocument;
  redirectUri: string;
  returnsTo: string;
  state: string | undefined;
  challenge: string;
}

async function readRequest(ctx: Ctx, input: AgentSignInRequest): Promise<Asked | AgentSignInDone> {
  const { query } = check(AgentSignInRequestSchema, input, "Request");
  const origin = signInOrigin(ctx);
  if (!origin) throw new ServiceError("invalid", "An assistant can't be connected at this address: it takes the server's https address, or this computer's own.");
  if (!query.client_id || !query.redirect_uri) {
    throw new ServiceError("invalid", "This address doesn't come from an app that can be connected: it doesn't say which app it is. Start again from the assistant.");
  }
  const document = await readApp(ctx, query.client_id);
  const to = returnsTo(document, query.redirect_uri);
  if (to === null) throw new ServiceError("invalid", `${document.app.host} doesn't say that this app's answers may go where it asks, so nothing was sent there.`);
  const asked = { origin, document, redirectUri: query.redirect_uri, returnsTo: to, state: query.state };
  const refuse = (error: string, words: string): AgentSignInDone => ({ redirect: answer(asked, { error, error_description: words }), refused: words });
  if (query.response_type !== "code") return refuse("unsupported_response_type", "The app asked in a way this server doesn't answer (it takes response_type=code).");
  // Always the hashed kind: the plain one would let anybody who sees the request use the code.
  if (!/^[A-Za-z0-9_-]{43}$/.test(query.code_challenge ?? "") || query.code_challenge_method !== "S256") {
    return refuse("invalid_request", "The app didn't send the proof key this server needs (PKCE with S256).");
  }
  if (query.resource !== undefined && query.resource !== connectorAt(origin)) {
    return refuse("invalid_target", `The app asked for another address than this server's connector, ${connectorAt(origin)}.`);
  }
  return { ...asked, challenge: query.code_challenge! };
}

/** The app's address with an answer in it, `iss` included (RFC 9207), so the app knows which server it comes from. */
function answer(asked: Pick<Asked, "origin" | "redirectUri" | "state">, parameters: Record<string, string>): string {
  const url = new URL(asked.redirectUri);
  for (const [name, value] of Object.entries(parameters)) url.searchParams.set(name, value);
  if (asked.state !== undefined) url.searchParams.set("state", asked.state);
  url.searchParams.set("iss", asked.origin);
  return url.href;
}

/** This app's connections, the oldest first. */
function connectionsOf(ctx: Ctx, app: string): Promise<DeviceRow[]> {
  return ctx.db.select().from(devices).where(and(eq(devices.app, app), isNull(devices.revokedAt))).orderBy(devices.createdAt);
}

export async function agentSignIn(ctx: Ctx, caller: Caller, request: AgentSignInRequest): Promise<AgentSignIn | AgentSignInDone> {
  requirePerson(caller, "connect an assistant");
  const asked = await readRequest(ctx, request);
  if ("redirect" in asked) return asked;
  const { app } = asked.document;
  return { app: { ...app, returnsTo: asked.returnsTo }, connected: (await connectionsOf(ctx, app.id)).map(toDevice) };
}

/** Allowed, a code for the app to trade for its tokens (tokens.ts): the agent begins there, not here. */
export async function answerAgentSignIn(ctx: Ctx, caller: Caller, request: AgentSignInRequest, input: AgentSignInAnswer): Promise<AgentSignInDone> {
  requirePerson(caller, "connect an assistant");
  const said = check(AgentSignInAnswerSchema, input, "Answer");
  const asked = await readRequest(ctx, request);
  if ("redirect" in asked) return asked;
  if (!said.allow) return { redirect: answer(asked, { error: "access_denied", error_description: "The person said no." }) };
  const app = asked.document.app.id;
  if (Object.keys(said.levels).length === 0) throw new ServiceError("invalid", "Choose at least one inbox it may read");
  await assertInboxes(ctx, Object.keys(said.levels));
  if (said.replaces && !(await connectionsOf(ctx, app)).some((device) => device.id === said.replaces)) {
    throw new ServiceError("invalid", "The connection to replace isn't one of this app's");
  }
  const code = CODE_PREFIX + base64url(ctx.host.random.bytes(32));
  await runBatch(ctx, [
    ctx.db.delete(agentCodes).where(lte(agentCodes.expiresAt, ctx.now())),
    ctx.db.insert(agentCodes).values({
      codeHash: await sha256(code),
      app,
      redirectUri: asked.redirectUri,
      challenge: asked.challenge,
      resource: connectorAt(asked.origin),
      name: said.name,
      levels: said.levels,
      replaces: said.replaces ?? null,
      expiresAt: ctx.now() + CODE_TTL_MS,
      agentId: null,
    }),
  ]);
  return { redirect: answer(asked, { code }) };
}
