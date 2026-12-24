// How an Outlook inbox keeps its access. Microsoft gives a new refresh token with every use of the one before and asks
// that the old one be thrown away, so the provider hands each over (`ProviderOptions.onRefreshToken`) and it is stored,
// sealed, before the access that came with it is used.

import { eq } from "drizzle-orm";
import { inboxes, type InboxRow } from "../db/index.ts";
import type { Ctx } from "../service/context.ts";
import { getInbox } from "../service/store.ts";

/** What is sealed for an inbox connected by signing in with Microsoft: no secret but the token. */
export interface SignedInMicrosoft {
  signIn: "microsoft";
  clientId: string;
  tenant: string;
  refreshToken: string;
}

/**
 * Keeps the refresh tokens Microsoft gives the provider opened with `inbox`'s credentials, one after the other. Once
 * the inbox is gone or holds other credentials (signed in again meanwhile), a token of the old ones is dropped.
 */
export function keepRefreshTokens(ctx: Ctx, inbox: InboxRow): (refreshToken: string) => Promise<void> {
  let held = inbox.credentials;
  return (refreshToken) => ctx.lock.run(async () => {
    const row = await getInbox(ctx, inbox.id);
    if (!row || row.credentials !== held) return;
    const stored = JSON.parse(await ctx.host.secrets.open(held, inbox.id)) as object;
    const sealed = await ctx.host.secrets.seal(JSON.stringify({ ...stored, refreshToken }), inbox.id);
    await ctx.db.update(inboxes).set({ credentials: sealed }).where(eq(inboxes.id, inbox.id));
    held = sealed;
  });
}
