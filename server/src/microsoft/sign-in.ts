// Connecting Outlook by signing in with Microsoft (docs/contract-sync.md). A person's app starts a sign-in, opens
// Microsoft's address and catches the one Microsoft sends it back to; it hands that over whole, and the server checks
// it, trades its code for a token with the PKCE verifier, learns the mailbox's address from Microsoft, then connects
// a new inbox or reconnects one in place.
//
// Sign-ins live in this process's memory only, as Google's do: the state and the verifier never reach the disk, and
// a restart ends those under way.

import {
  INBOX_ICONS,
  microsoftRedirectUri,
  ServiceError,
  type Caller,
  type InboxConnection,
  type MicrosoftClient,
  type MicrosoftSignIn,
  type MicrosoftSignInFailure,
  type MicrosoftSignInFinish,
  type MicrosoftSignInInfo,
  type MicrosoftSignInInput,
  type MicrosoftSignInStart,
} from "@usualmail/core";
import { and, eq } from "drizzle-orm";
import * as v from "valibot";
import { loadState, saveState } from "../ai/state.ts";
import { inboxes } from "../db/index.ts";
import { pkce } from "../google/oauth.ts";
import { requireInbox, requirePerson } from "../service/access.ts";
import type { Ctx } from "../service/context.ts";
import { insertInbox, replaceCredentials, verifyWith, type NewInbox, type Verified } from "../service/inboxes.ts";
import { check } from "../service/schemas.ts";
import { getInbox } from "../service/store.ts";
import { base64url, errorMessage, iso } from "../util.ts";
import type { SignedInMicrosoft } from "./credentials.ts";
import { adminConsentUrl, authorizationUrl, exchangeCode, MicrosoftRefusal, refusalFrom } from "./oauth.ts";
import { refused, words } from "./words.ts";

/** How long a person has to come back from Microsoft. */
const LIFETIME_MS = 10 * 60_000;
/** How long how it ended can be asked again, from its start. */
const KEPT_MS = 60 * 60_000;
/** The slate hat's colour, for a new inbox given none. */
const DEFAULT_COLOR = "#5A697C";

/** A sign-in this process knows. */
export interface MicrosoftEntry {
  deviceId: string;
  state: string;
  verifier: string;
  client: Required<MicrosoftClient>;
  /** The input named the registration, so the server keeps it once a mailbox is connected with it. */
  given: boolean;
  redirectUri: string;
  inboxId?: string;
  newInbox: Pick<Partial<NewInbox>, "name" | "color" | "icon">;
  startedAt: number;
  /** How it ended, once it was finished: asked again, it answers the same. */
  outcome?: Promise<MicrosoftSignIn>;
}

const ClientSchema = v.strictObject({
  clientId: v.pipe(v.string(), v.trim(), v.toLowerCase(), v.regex(/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/, "An application ID looks like 00000000-0000-0000-0000-000000000000")),
  // It becomes part of the address the code and the token are sent to.
  tenant: v.optional(v.pipe(v.string(), v.trim(), v.toLowerCase(), v.regex(/^[a-z0-9][a-z0-9.-]{0,252}$/, "A directory is its ID, its domain, common, organizations or consumers"))),
});

const InputSchema = v.strictObject({
  inboxId: v.optional(v.pipe(v.string(), v.minLength(1), v.maxLength(200))),
  name: v.optional(v.pipe(v.string(), v.trim(), v.minLength(1), v.maxLength(100))),
  color: v.optional(v.pipe(v.string(), v.regex(/^#[0-9A-Fa-f]{6}$/, "A colour is #RRGGBB"), v.toUpperCase())),
  icon: v.optional(v.picklist(INBOX_ICONS)),
  client: v.optional(ClientSchema),
});

const FinishSchema = v.strictObject({ callback: v.pipe(v.string(), v.minLength(1), v.maxLength(16_000)) });

/** Whether Outlook can be connected here at all, and whether the server has an app registration to do it with. */
export async function microsoftSignInInfo(ctx: Ctx): Promise<MicrosoftSignInInfo | null> {
  if (!ctx.providers.get("outlook")) return null;
  return { available: (await loadState(ctx)).microsoftClient !== null };
}

export async function startMicrosoftSignIn(ctx: Ctx, caller: Caller, input: MicrosoftSignInInput): Promise<MicrosoftSignInStart> {
  requirePerson(caller, "sign in with Microsoft");
  const { inboxId, client: given, ...newInbox } = check(InputSchema, input, "Microsoft sign-in");
  if (!ctx.providers.get("outlook")) throw new ServiceError("invalid", "This server has no outlook provider installed");
  if (inboxId !== undefined && Object.keys(newInbox).length) {
    throw new ServiceError("invalid", "Microsoft sign-in: name, color and icon are for a new inbox; a reconnected inbox keeps its own");
  }
  const inbox = inboxId === undefined ? undefined : await requireInbox(ctx, caller, inboxId);
  if (inbox && inbox.provider !== "outlook") throw new ServiceError("invalid", "Only an Outlook inbox can be reconnected by signing in with Microsoft");
  const client = given ? { clientId: given.clientId, tenant: given.tenant ?? "common" } : clientOf(inbox?.connection) ?? (await loadState(ctx)).microsoftClient;
  if (!client) throw new ServiceError("conflict", words.noRegistration);

  const now = ctx.now();
  prune(ctx, now);
  const id = ctx.id("msi");
  const { verifier, challenge } = await pkce((length) => ctx.host.random.bytes(length));
  const entry: MicrosoftEntry = {
    deviceId: caller.actor.kind === "person" ? caller.actor.deviceId : "",
    state: base64url(ctx.host.random.bytes(32)),
    verifier,
    client,
    given: given !== undefined,
    redirectUri: microsoftRedirectUri(client.clientId),
    ...(inboxId !== undefined && { inboxId }),
    newInbox,
    startedAt: now,
  };
  ctx.microsoftSignIns.set(id, entry);
  const url = authorizationUrl({
    authority: ctx.microsoft.authority,
    client,
    redirectUri: entry.redirectUri,
    state: entry.state,
    challenge,
    loginHint: inbox?.address,
  });
  return { id, url, redirectUri: entry.redirectUri, expiresAt: iso(now + LIFETIME_MS) };
}

/** The registration an Outlook inbox is connected with: it signs in again with that one, whatever the server's is now. */
function clientOf(connection: InboxConnection | null | undefined): Required<MicrosoftClient> | null {
  return connection?.kind === "outlook" ? { clientId: connection.clientId, tenant: connection.tenant } : null;
}

export async function finishMicrosoftSignIn(ctx: Ctx, caller: Caller, id: string, input: MicrosoftSignInFinish): Promise<MicrosoftSignIn> {
  requirePerson(caller, "sign in with Microsoft");
  const { callback } = check(FinishSchema, input, "Microsoft sign-in");
  prune(ctx, ctx.now());
  const entry = ctx.microsoftSignIns.get(id);
  if (!entry || caller.actor.kind !== "person" || entry.deviceId !== caller.actor.deviceId) {
    throw new ServiceError("not_found", "No such sign-in with Microsoft");
  }
  if (entry.outcome) return entry.outcome;
  const answer = answerIn(callback, entry);
  // Taken before anything is awaited, so an address handed over twice is used once and answered alike.
  const { verifier } = entry;
  entry.verifier = "";
  entry.outcome = finish(ctx, caller, entry, answer, verifier).catch((error: unknown) => {
    if (!(error instanceof MicrosoftRefusal)) ctx.host.log.error("A sign-in with Microsoft failed unexpectedly", errorMessage(error));
    const { failure, message } = error instanceof MicrosoftRefusal ? refused(error) : { failure: "microsoft_error" as const, message: words.failed };
    const adminUrl = failure === "needs_admin" || failure === "declined" ? adminConsentUrl(entry.client, entry.redirectUri) : null;
    return { ...fail(entry, failure, message), ...(adminUrl && { adminUrl }) };
  });
  return entry.outcome;
}

/** What the address Microsoft sent the person back to says, once it is this sign-in's: its scheme, host and state. */
function answerIn(callback: string, entry: MicrosoftEntry): URLSearchParams {
  const expected = new URL(entry.redirectUri);
  let url: URL | null = null;
  try {
    url = new URL(callback);
  } catch {
    // Not an address at all.
  }
  if (!url || url.protocol !== expected.protocol || url.host !== expected.host || url.searchParams.get("state") !== entry.state) {
    throw new ServiceError("invalid", words.notThisSignIn);
  }
  return url.searchParams;
}

async function finish(ctx: Ctx, caller: Caller, entry: MicrosoftEntry, answer: URLSearchParams, verifier: string): Promise<MicrosoftSignIn> {
  if (ctx.now() > entry.startedAt + LIFETIME_MS) return fail(entry, "expired", words.expired);
  const code = answer.get("code");
  if (!code) throw refusalFrom(answer.get("error"), answer.get("error_description"));
  const { client, redirectUri } = entry;
  const refreshToken = await exchangeCode(ctx.microsoft.fetch ?? ((url, init) => fetch(url, init)), { client, redirectUri, code, verifier });
  if (!refreshToken) return fail(entry, "no_refresh_token", words.noRefreshToken);

  // Whose mailbox it is, asked with the token, which Microsoft replaces as it is used.
  let verified: Verified;
  try {
    const signedIn: SignedInMicrosoft = { signIn: "microsoft", ...client, refreshToken };
    verified = await verifyWith(ctx.providers.get("outlook")!, signedIn, iso(ctx.now()));
  } catch (error) {
    return fail(entry, "mailbox_error", words.mailboxError(errorMessage(error).slice(0, 300)));
  }
  const address = verified.address.toLowerCase();
  const { credentials } = verified;
  const connection: InboxConnection = { kind: "outlook", ...client, signIn: "microsoft" };

  let target = entry.inboxId;
  if (target !== undefined) {
    const inbox = await getInbox(ctx, target);
    if (!inbox) return fail(entry, "cancelled", words.inboxRemoved);
    if (inbox.address !== address) return fail(entry, "wrong_account", words.wrongAccount(address, inbox.address));
  } else {
    target = (await ctx.db.select({ id: inboxes.id }).from(inboxes).where(and(eq(inboxes.address, address), eq(inboxes.provider, "outlook"))).get())?.id;
  }
  const reconnected = target !== undefined;
  if (target !== undefined) {
    try {
      await replaceCredentials(ctx, caller, target, { credentials, connection });
    } catch (error) {
      if (error instanceof ServiceError && error.code === "not_found") return fail(entry, "cancelled", words.inboxRemoved);
      throw error;
    }
  } else {
    const { name = address, color = DEFAULT_COLOR, icon } = entry.newInbox;
    target = (await insertInbox(ctx, { name, color, ...(icon && { icon }), provider: "outlook", address, connection, credentials }, ctx.now())).id;
  }
  if (entry.given) await ctx.lock.run(() => saveState(ctx, { microsoftClient: client }));
  return { state: "connected", inboxId: target, reconnected, message: reconnected ? words.reconnected(address) : words.connected(address) };
}

function fail(entry: MicrosoftEntry, failure: MicrosoftSignInFailure, message: string): MicrosoftSignIn {
  return { state: "failed", failure, message, ...(entry.inboxId !== undefined && { inboxId: entry.inboxId }) };
}

function prune(ctx: Ctx, now: number): void {
  for (const [id, entry] of ctx.microsoftSignIns) if (entry.startedAt + KEPT_MS <= now) ctx.microsoftSignIns.delete(id);
}
