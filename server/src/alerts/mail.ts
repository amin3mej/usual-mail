// The mail an alert is about, and what the server finds in it.

import type { ProviderKind } from "@usualmail/core";
import { eq } from "drizzle-orm";
import { trustsChecker } from "../ai/gate.ts";
import { avatarDomain } from "../avatars/rules.ts";
import { findLink, type FoundLink } from "../codes/link.ts";
import { messages, type AlertRow, type InboxRow, type MessageRow, type ThreadRow } from "../db/index.ts";
import type { Ctx } from "../service/context.ts";
import { getInbox, getThread } from "../service/store.ts";

export interface AlertMail {
  message: MessageRow;
  thread: ThreadRow;
  inbox: InboxRow;
}

/** Null once any of it is gone. */
export async function alertMail(ctx: Ctx, row: AlertRow): Promise<AlertMail | null> {
  const message = row.messageId ? await ctx.db.select().from(messages).where(eq(messages.id, row.messageId)).get() : undefined;
  const thread = message && await getThread(ctx, message.threadId);
  const inbox = thread && await getInbox(ctx, thread.inboxId);
  return message && thread && inbox ? { message, thread, inbox } : null;
}

/** The sign-in link the pill would show, only where the provider proved who sent it (codes/recent.ts). */
export function signInLink(ctx: Ctx, { message, inbox }: AlertMail): FoundLink | null {
  const suffixes = ctx.avatars?.suffixes;
  const proved = suffixes && trustsChecker(inbox.provider as ProviderKind) ? avatarDomain(message.fromVerified, message.from.email, suffixes) : null;
  return findLink(message.text, message.html, proved);
}
