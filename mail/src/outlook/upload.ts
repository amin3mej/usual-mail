/**
 * Adding a file to a draft: in one request while it is small, else in pieces through an upload session, whose address
 * carries its own token and is a secret. Each piece is sent once more when the connection breaks; when Outlook then
 * won't have it (it may have taken it the first time), the file is started over in a new session.
 */
import type { OutgoingFile } from "@usualmail/core";
import {
  errorOf, GraphDataError, GraphUnreachable, hasCode, isOk, messageUrl, OutcomeUnknown, pathOf, queryOf, type GraphAnswer, type GraphClient,
} from "./client.ts";

/** Microsoft says "under 3 MB" for one request; a little less, since a request holds more than the file. */
const POST_MOST = 2_900_000;
/** Microsoft advises pieces under 4 MB. */
const PIECE = 3 * 1024 * 1024;
const TRIES = 2;

/** Adds the file; `there` is how many files the draft has already, which tells a lost answer from a lost request. */
export async function uploadFile(client: GraphClient, draft: string, file: OutgoingFile, there: number): Promise<void> {
  const small = file.content.byteLength <= POST_MOST;
  const first = small ? await post(client, draft, file, there) : await inPieces(client, draft, file);
  if (isOk(first)) return;
  // Where exactly the line is isn't said in bytes: on the other side of it, the other way works.
  const other = small && (first.status === 413 || hasCode(first, "ErrorRequestEntityTooLarge"))
    ? await inPieces(client, draft, file)
    : !small && hasCode(first, "ErrorAttachmentSizeShouldNotBeLessThanMinimumSize") ? await post(client, draft, file, there) : first;
  if (!isOk(other)) throw errorOf(other);
}

/** How many files a draft has. */
export async function countFiles(client: GraphClient, draft: string): Promise<number> {
  let count = 0;
  for (let url: string | undefined = `${messageUrl(draft)}/attachments${queryOf({ $select: "id" })}`; url !== undefined;) {
    const page: { value?: unknown[]; "@odata.nextLink"?: string } | undefined = await client.request({ method: "GET", url });
    count += page?.value?.length ?? 0;
    const next: string | undefined = page?.["@odata.nextLink"];
    url = next === undefined ? undefined : pathOf(next);
  }
  return count;
}

async function post(client: GraphClient, draft: string, file: OutgoingFile, there: number): Promise<GraphAnswer> {
  const url = `${messageUrl(draft)}/attachments`;
  const json = {
    "@odata.type": "#microsoft.graph.fileAttachment",
    ...describe(file),
    contentBytes: Buffer.from(file.content.buffer, file.content.byteOffset, file.content.byteLength).toString("base64"),
  };
  for (let attempt = 1; ; attempt++) {
    try {
      return await client.answer({ method: "POST", url, json, once: true, slow: true });
    } catch (error) {
      if (!(error instanceof OutcomeUnknown) || attempt === TRIES) throw error;
      if ((await countFiles(client, draft)) > there) return { status: 201, body: undefined };
    }
  }
}

async function inPieces(client: GraphClient, draft: string, file: OutgoingFile): Promise<GraphAnswer> {
  const json = { AttachmentItem: { attachmentType: "file", size: file.content.byteLength, ...describe(file) } };
  for (let attempt = 1; ; attempt++) {
    const made = await client.answer({ method: "POST", url: `${messageUrl(draft)}/attachments/createUploadSession`, json });
    if (!isOk(made)) return made;
    const address = (made.body as { uploadUrl?: unknown } | undefined)?.uploadUrl;
    if (typeof address !== "string" || !address.startsWith("https://")) throw new GraphDataError("Outlook gave no address to upload a file to.");
    const last = await pieces(client, address, file.content);
    if (last.status === 201) return last;
    await client.upload("DELETE", address).catch(() => {});
    if (attempt === TRIES) return isOk(last) ? { status: 500, body: undefined } : last;
  }
}

/** Sends the file piece by piece; the answer to the last one is 201. */
async function pieces(client: GraphClient, address: string, content: Uint8Array): Promise<GraphAnswer> {
  let answer: GraphAnswer = { status: 500, body: undefined };
  for (let from = 0; from < content.byteLength;) {
    const piece = content.subarray(from, Math.min(from + PIECE, content.byteLength));
    const headers = { "content-type": "application/octet-stream", "content-range": `bytes ${from}-${from + piece.byteLength - 1}/${content.byteLength}` };
    answer = await sendPiece(client, address, headers, piece);
    if (answer.status !== 200) return answer;
    // Outlook says where it wants the next piece from.
    const next = Number.parseInt(String((answer.body as { nextExpectedRanges?: unknown[] } | undefined)?.nextExpectedRanges?.[0] ?? ""), 10);
    const after = Number.isSafeInteger(next) ? next : from + piece.byteLength;
    if (after <= from) return { status: 500, body: undefined };
    from = after;
  }
  return answer;
}

async function sendPiece(client: GraphClient, address: string, headers: Record<string, string>, piece: Uint8Array): Promise<GraphAnswer> {
  for (let attempt = 0; ; attempt++) {
    let answer: GraphAnswer | undefined;
    try {
      answer = await client.upload("PUT", address, headers, piece);
      if (answer.status !== 429 && answer.status < 500) return answer;
    } catch (error) {
      if (!(error instanceof GraphUnreachable) || attempt === TRIES) throw error;
    }
    if (answer && attempt === TRIES) return answer;
    await client.sleep(Math.max(1000 * 2 ** attempt, 1000 * (Number(answer?.retryAfter) || 0)));
  }
}

function describe(file: OutgoingFile): Record<string, unknown> {
  return { name: file.filename, contentType: file.mimeType, ...(file.contentId !== undefined && { isInline: true, contentId: file.contentId }) };
}
