// The files of a draft (docs/contract-sending.md, "Files"): added ones, kept here until the draft is sent or deleted, and
// those of a mail being forwarded, which stay in the mailbox until then.

import { DRAFT_FILES_MAX, ServiceError, type DraftFile, type DraftFileInput, type OutgoingFile } from "@usualmail/core";
import { and, asc, eq, inArray } from "drizzle-orm";
import { attachments, draftFileParts, draftFiles, messages, type AttachmentRow, type DraftFileRow, type DraftRow } from "../db/index.ts";
import { inList } from "../db/params.ts";
import type { Ctx } from "../service/context.ts";
import { runBatch } from "../service/store.ts";
import { errorMessage } from "../util.ts";

/** A part of a file's bytes, a row each: under a Durable Object's row limit, and small enough to hold while writing. */
const PART_BYTES = 1024 * 1024;

const MB = 1024 * 1024;

/** The size of a file in words a person reads: "340 KB", "12.4 MB". */
export function sizeWords(size: number): string {
  if (size < 1000) return `${size} bytes`;
  if (size < MB) return `${Math.max(1, Math.round(size / 1024))} KB`;
  const mb = size / MB;
  return `${mb >= 100 || Number.isInteger(mb) ? Math.round(mb) : mb.toFixed(1)} MB`;
}

export function toDraftFile(row: DraftFileRow | AttachmentRow): DraftFile {
  const file: DraftFile = { id: row.id, filename: row.filename, mimeType: row.mimeType, size: row.size };
  if ("messageId" in row) file.forwarded = true;
  return file;
}

/** The files of each of these drafts, the forwarded mail's first, then the added ones in the order they were added. */
export async function filesOf(ctx: Ctx, rows: readonly DraftRow[]): Promise<Map<string, DraftFile[]>> {
  const out = new Map<string, DraftFile[]>(rows.map((row) => [row.id, []]));
  const forwards = rows.filter((row) => row.forwardOf !== null);
  if (forwards.length) {
    const originals = await ctx.db.select().from(attachments)
      .where(and(inList(attachments.messageId, [...new Set(forwards.map((row) => row.forwardOf!))]), eq(attachments.inline, false)))
      .orderBy(asc(attachments.position));
    for (const row of forwards) {
      out.get(row.id)!.push(...originals.filter((a) => a.messageId === row.forwardOf && !row.droppedFiles.includes(a.id)).map(toDraftFile));
    }
  }
  if (rows.length) {
    const added = await ctx.db.select().from(draftFiles).where(inList(draftFiles.draftId, rows.map((row) => row.id)))
      .orderBy(asc(draftFiles.createdAt), asc(draftFiles.id));
    for (const file of added) out.get(file.draftId)!.push(toDraftFile(file));
  }
  return out;
}

/** Refuses files that would weigh too much together, or be too many, in words a person reads. */
export function assertFits(ctx: Ctx, files: ReadonlyArray<{ size: number }>): void {
  const limit = ctx.limits.draftFileBytes;
  if (files.length > DRAFT_FILES_MAX) throw new ServiceError("invalid", `A mail can carry at most ${DRAFT_FILES_MAX} files`);
  const total = files.reduce((sum, file) => sum + file.size, 0);
  if (total > limit) {
    throw new ServiceError("invalid", `These files are too large to send: ${sizeWords(total)} together, and this server sends at most ${sizeWords(limit)}`);
  }
}

/** A name a file may go out under: no path, no control or direction characters, never empty. */
export function fileName(name: string): string {
  const base = name.split(/[\\/]/).pop() ?? "";
  const clean = base.replace(/[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069\u2028\u2029]/g, "").trim().slice(0, 200);
  return clean || "file";
}

function mimeType(type: string): string {
  const plain = type.split(";")[0]!.trim().toLowerCase();
  return /^[\w.+-]+\/[\w.+-]+$/.test(plain) ? plain : "application/octet-stream";
}

/** Stores a file for a draft. The caller has checked who asks and that it fits. Under the lock. */
export async function storeFile(ctx: Ctx, draftId: string, input: DraftFileInput): Promise<void> {
  const id = ctx.id("dfl");
  const parts = [];
  for (let n = 0, at = 0; at < input.content.byteLength; n++, at += PART_BYTES) {
    parts.push({ fileId: id, n, data: input.content.subarray(at, at + PART_BYTES) });
  }
  await runBatch(ctx, [
    ctx.db.insert(draftFiles).values({
      id, draftId, filename: fileName(input.filename), mimeType: mimeType(input.mimeType), size: input.content.byteLength, createdAt: ctx.now(),
    }),
    // A part a statement, so none binds more than a part's bytes.
    ...parts.map((part) => ctx.db.insert(draftFileParts).values(part)),
  ]);
}

/** Statements that delete the added files of these drafts, parts first. */
export function fileDeletions(ctx: Ctx, draftIds: readonly string[], fileId?: string) {
  const files = ctx.db.select({ id: draftFiles.id }).from(draftFiles)
    .where(fileId === undefined ? inList(draftFiles.draftId, draftIds) : and(inList(draftFiles.draftId, draftIds), eq(draftFiles.id, fileId)));
  return [
    ctx.db.delete(draftFileParts).where(inArray(draftFileParts.fileId, files)),
    ctx.db.delete(draftFiles).where(fileId === undefined ? inList(draftFiles.draftId, draftIds) : and(inList(draftFiles.draftId, draftIds), eq(draftFiles.id, fileId))),
  ];
}

/** An added file's bytes, read a part at a time. */
export async function storedContent(ctx: Ctx, file: Pick<DraftFileRow, "id" | "size">): Promise<Uint8Array> {
  const out = new Uint8Array(file.size);
  let at = 0;
  for (let n = 0; at < file.size; n++) {
    const part = await ctx.db.select({ data: draftFileParts.data }).from(draftFileParts)
      .where(and(eq(draftFileParts.fileId, file.id), eq(draftFileParts.n, n))).get();
    if (!part) throw new Error("A file of this draft is no longer whole. Add it again.");
    out.set(part.data, at);
    at += part.data.byteLength;
  }
  return out;
}

/** A forwarded mail's file, read from its mailbox. Outside the lock. */
export async function mailboxContent(ctx: Ctx, attachment: AttachmentRow): Promise<Uint8Array> {
  const message = await ctx.db.select({ ref: messages.ref, inboxId: messages.inboxId }).from(messages).where(eq(messages.id, attachment.messageId)).get();
  if (!message) throw new Error("The mail being forwarded is no longer here");
  try {
    return await (await ctx.hooks.provider(message.inboxId)).fetchAttachment(message.ref, attachment.providerId);
  } catch (error) {
    throw new Error(`Couldn't read "${attachment.filename}" from the mailbox: ${errorMessage(error)}`);
  }
}

/**
 * Every file a draft goes out with, its bytes read: the forwarded mail's own (those not taken off, and the pictures its
 * HTML shows, by their Content-ID), then the added ones. Outside the lock; the mailbox may take a while.
 */
export async function outgoingFiles(ctx: Ctx, draft: DraftRow, shownPictures: ReadonlySet<string>): Promise<OutgoingFile[]> {
  const out: OutgoingFile[] = [];
  if (draft.forwardOf) {
    const originals = await ctx.db.select().from(attachments).where(eq(attachments.messageId, draft.forwardOf)).orderBy(asc(attachments.position));
    const wanted = originals.filter((a) => a.inline ? a.contentId !== null && shownPictures.has(a.contentId) : !draft.droppedFiles.includes(a.id));
    const added = await ctx.db.select({ size: draftFiles.size }).from(draftFiles).where(eq(draftFiles.draftId, draft.id));
    assertFits(ctx, [...wanted, ...added]);
    for (const row of wanted) {
      const content = await mailboxContent(ctx, row);
      out.push({ filename: fileName(row.filename), mimeType: row.mimeType, content, ...(row.inline && row.contentId && { contentId: row.contentId }) });
    }
  }
  const added = await ctx.db.select().from(draftFiles).where(eq(draftFiles.draftId, draft.id)).orderBy(asc(draftFiles.createdAt), asc(draftFiles.id));
  for (const row of added) out.push({ filename: row.filename, mimeType: row.mimeType, content: await storedContent(ctx, row) });
  return out;
}
