// What an alert says (docs/contract-alerts.md, "What it says"): composed from the store each time, never kept and never
// logged.

import { ALERT_BODY_MAX, ALERT_SUBTITLE_MAX, ALERT_TITLE_MAX, type Address, type MailAlert } from "@usualmail/core";
import { count, eq } from "drizzle-orm";
import { snippetText } from "../ai/text.ts";
import { codeSender, findCode } from "../codes/find.ts";
import { drafts, inboxes, type AlertRow, type InboxRow } from "../db/index.ts";
import type { Ctx } from "../service/context.ts";
import { getInbox, getThread, senderStatus } from "../service/store.ts";
import { iso } from "../util.ts";
import { alertMail, signInLink, type AlertMail } from "./mail.ts";

/** The alert a decided row stands for, or null once what it is about is gone. */
export async function compose(ctx: Ctx, row: AlertRow): Promise<MailAlert | null> {
  const said = await words(ctx, row);
  if (!said || !row.kind) return null;
  const subtitle = oneLine(said.subtitle ?? "", ALERT_SUBTITLE_MAX);
  return {
    id: row.id,
    kind: row.kind,
    inboxId: row.inboxId,
    ...(row.threadId && { threadId: row.threadId }),
    ...(row.messageId && { messageId: row.messageId }),
    ...(row.draftId && { draftId: row.draftId }),
    title: oneLine(said.title, ALERT_TITLE_MAX),
    ...(subtitle && { subtitle }),
    body: oneLine(said.body, ALERT_BODY_MAX),
    ...(said.code && { code: said.code }),
    at: iso(row.at),
  };
}

interface Words {
  title: string;
  subtitle?: string;
  body: string;
  code?: string;
}

async function words(ctx: Ctx, row: AlertRow): Promise<Words | null> {
  if (row.kind === "send_failed") return failedSend(ctx, row);
  if (row.kind === "come_back") return cameBack(ctx, row);
  const mail = await alertMail(ctx, row);
  if (!mail) return null;
  if (row.kind === "code") return codeWords(ctx, mail);
  const { message, thread, inbox } = mail;
  if (row.kind === "new_sender") {
    return { title: `Someone new: ${message.from.email}`, subtitle: subjectOf(message.subject), body: `Waiting in Screening${await inInbox(ctx, inbox)}` };
  }
  // The summary while it tells of this mail; else the mail's own first words.
  const summary = thread.summary && !thread.summaryDue ? thread.summary : snippetText(message.text, message.html, ALERT_BODY_MAX);
  return { title: `${nameOf(message.from)}${await inInbox(ctx, inbox)}`, subtitle: subjectOf(message.subject), body: summary };
}

/** Who a code is from follows the pill: a sender not let in by the domain alone (codes/recent.ts). */
async function codeWords(ctx: Ctx, mail: AlertMail): Promise<Words | null> {
  const { message, inbox } = mail;
  const { name, domain } = codeSender(message.from, ctx.avatars?.suffixes ?? null);
  const letIn = (await senderStatus(ctx, inbox.id, message.from.email.toLowerCase())) === "known";
  const who = letIn && name ? `${name} · ${domain}` : domain;
  const code = findCode(message.subject, message.text, message.html);
  if (code) return { title: `Code: ${code}`, subtitle: who, body: inbox.name, code };
  const link = signInLink(ctx, mail);
  return link && { title: link.kind === "sign_in" ? "Sign-in link" : "Confirmation link", subtitle: who, body: inbox.name };
}

async function cameBack(ctx: Ctx, row: AlertRow): Promise<Words | null> {
  const thread = row.threadId ? await getThread(ctx, row.threadId) : undefined;
  const inbox = thread && await getInbox(ctx, thread.inboxId);
  if (!thread || !inbox) return null;
  const others = thread.participants.filter((person) => person.email.toLowerCase() !== inbox.address.toLowerCase());
  return {
    title: subjectOf(thread.subject),
    subtitle: `${others.map(nameOf).join(", ") || inbox.address}${await inInbox(ctx, inbox)}`,
    body: thread.comeBackIfNoReply ? "Nobody has answered yet" : "Back, as you asked",
  };
}

async function failedSend(ctx: Ctx, row: AlertRow): Promise<Words | null> {
  const draft = row.draftId ? await ctx.db.select().from(drafts).where(eq(drafts.id, row.draftId)).get() : undefined;
  return draft?.state === "failed" ? { title: "Not sent", subtitle: subjectOf(draft.subject), body: draft.error ?? "Open it to send it again" } : null;
}

/** " · Northwind" when there is more than one inbox, else nothing. */
async function inInbox(ctx: Ctx, inbox: InboxRow): Promise<string> {
  const all = await ctx.db.select({ n: count() }).from(inboxes).get();
  return (all?.n ?? 0) > 1 ? ` · ${inbox.name}` : "";
}

function nameOf(person: Address): string {
  return person.name?.trim() || person.email;
}

function subjectOf(subject: string): string {
  return subject.trim() || "(no subject)";
}

const graphemes = new Intl.Segmenter(undefined, { granularity: "grapheme" });

/** One line without control and direction characters, cut by whole characters. */
function oneLine(text: string, longest: number): string {
  const line = text.replace(/(?![\u200c\u200d])[\p{Cc}\p{Cf}]/gu, " ").replace(/\s+/gu, " ").trim();
  if (line.length <= longest) return line;
  const kept: string[] = [];
  let size = 0;
  for (const { segment } of graphemes.segment(line)) {
    size += segment.length;
    // One character may carry any number of marks, so their size counts too.
    if (kept.length === longest || size > longest * 4) return `${kept.slice(0, longest - 1).join("").trimEnd()}…`;
    kept.push(segment);
  }
  return line;
}
