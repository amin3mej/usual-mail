/**
 * Sending through Outlook: the mail is made here as MIME, put into Outlook as a draft, given the files that don't fit
 * into one request, and then that draft is sent. Outlook keeps the copy in Sent Items itself, under the draft's id.
 *
 * Until the draft is sent nothing has gone out: whatever fails before that deletes the draft and says so. Sending is
 * never tried twice: when it isn't clear whether Outlook took it, the draft itself is asked.
 */
import { SIGN_IN_REFUSED, type Address, type OutgoingFile, type OutgoingMessage, type SendResult } from "@usualmail/core";
import { composeMessage, describeFile, type ComposedMessage } from "../message/compose.ts";
import { SendUnsure } from "../web-api.ts";
import {
  errorOf, GraphDataError, GraphError, hasCode, isOk, literal, messageUrl, OutcomeUnknown, queryOf, type GraphAnswer, type GraphClient,
} from "./client.ts";
import { countFiles, uploadFile } from "./upload.ts";

/** A request takes 4 MB, and base64 makes the mail a third larger. */
const MIME_MOST = 2_900_000;
/** The largest file Outlook takes. */
const FILE_MOST = 150 * 1024 * 1024;
/** Too much was asked for: another way of asking changes nothing about that. */
const BUSY = new Set([429, 509]);
/** How long after a send that broke off the draft is asked what became of it. */
const LOOKS_MS = [2000, 4000, 8000];

interface Draft {
  id?: string;
  subject?: string | null;
  conversationId?: string;
  internetMessageId?: string;
  isDraft?: boolean;
  receivedDateTime?: string;
  toRecipients?: Recipient[];
  ccRecipients?: Recipient[];
  bccRecipients?: Recipient[];
}

interface Recipient {
  emailAddress?: { name?: string; address?: string };
}

const DRAFT_FIELDS = "id,subject,conversationId,internetMessageId,isDraft,toRecipients,ccRecipients,bccRecipients";

export async function sendOutlook(client: GraphClient, message: OutgoingMessage): Promise<SendResult> {
  const files = message.files ?? [];
  const tooLarge = files.find((file) => file.content.byteLength > FILE_MOST);
  if (tooLarge) throw new Error(`This mail wasn't sent. "${tooLarge.filename}" is larger than the 150 MB Outlook takes.`);
  const { composed, later } = await compose(message, files);
  const made = await createDraft(client, message, composed);
  const { id } = made;
  let messageId: string | undefined;
  try {
    const draft = made.internetMessageId && made.toRecipients
      ? made
      : await client.request<Draft>({ method: "GET", url: messageUrl(id) + queryOf({ $select: DRAFT_FIELDS }) });
    messageId = draft.internetMessageId?.trim().replace(/^<|>$/g, "");
    await settle(client, id, draft, message);
    let there = later.length ? await countFiles(client, id) : 0;
    for (const file of later) await uploadFile(client, id, file, there++);
  } catch (error) {
    throw notSent(error, await discard(client, id));
  }
  await sendDraft(client, id);
  return {
    messageId: messageId || composed.messageId,
    content: { ...composed.content, attachments: files.map(describeFile) },
  };
}

/** The mail with as many of its files as one request takes; the others, the largest first, are added to the draft. */
async function compose(message: OutgoingMessage, files: readonly OutgoingFile[]): Promise<{ composed: ComposedMessage; later: OutgoingFile[] }> {
  // Pictures the text shows stay with it while anything else can be left for later.
  const isShown = (file: OutgoingFile) => Number(file.contentId !== undefined);
  const bySize = [...files].sort((a, b) => isShown(a) - isShown(b) || b.content.byteLength - a.content.byteLength);
  const text = (message.text.length + (message.html?.length ?? 0)) * 1.4;
  const later: OutgoingFile[] = [];
  const size = () => files.reduce((sum, file) => (later.includes(file) ? sum : sum + file.content.byteLength * 1.38 + 500), text);
  while (later.length < files.length && size() > MIME_MOST) later.push(bySize[later.length]!);
  for (;;) {
    const composed = await composeMessage({ ...message, files: files.filter((file) => !later.includes(file)) }, { forms: "withBcc" });
    if (composed.rawWithBcc.byteLength <= MIME_MOST) return { composed, later: files.filter((file) => later.includes(file)) };
    if (later.length === files.length) throw new Error("This mail wasn't sent. Its text is larger than Outlook takes.");
    later.push(bySize[later.length]!);
  }
}

/**
 * Makes the draft. An answer is made from the mail it answers (`createReply`), which puts it into that conversation;
 * its In-Reply-To alone isn't said to. Where that mail isn't there any more, or Outlook won't, it is an ordinary draft.
 */
async function createDraft(client: GraphClient, message: OutgoingMessage, composed: ComposedMessage): Promise<Draft & { id: string }> {
  const mime = composed.rawWithBcc.toString("base64");
  const create = (url: string) => client.answer({ method: "POST", url, mime, once: true, slow: true });
  const original = await findOriginal(client, message).catch((error: unknown) => {
    throw notSent(error, "none");
  });
  let answer: GraphAnswer | undefined;
  try {
    if (original !== undefined) answer = await create(`${messageUrl(original)}/createReply`);
    if (!answer || !(isOk(answer) || BUSY.has(answer.status))) answer = await create("/me/messages");
  } catch (error) {
    // Made after all, maybe, but under an id that didn't arrive.
    throw notSent(error, error instanceof OutcomeUnknown || error instanceof GraphDataError ? "maybe" : "none");
  }
  if (!isOk(answer)) throw notSent(errorOf(answer), "none");
  const draft = answer.body as Draft | undefined;
  if (typeof draft?.id !== "string") throw notSent(new GraphDataError("Outlook didn't say which draft it made."), "maybe");
  return { ...draft, id: draft.id };
}

/** The mail an answer is for: by its Message-ID, in the conversation it is shown in; else the newest of that conversation. */
async function findOriginal(client: GraphClient, message: OutgoingMessage): Promise<string | undefined> {
  const find = async (filter: string) => {
    const query = queryOf({ $filter: filter, $select: "id,conversationId,isDraft,receivedDateTime", $top: 20 });
    const answer = await client.answer({ method: "GET", url: `/me/messages${query}` });
    if (answer.status === 429 || answer.status >= 500) throw errorOf(answer);
    const found = isOk(answer) ? (answer.body as { value?: Draft[] } | undefined)?.value ?? [] : [];
    // No order was asked for, which this filter doesn't take.
    return found.filter((one) => typeof one.id === "string" && !one.isDraft).sort((a, b) => (b.receivedDateTime ?? "").localeCompare(a.receivedDateTime ?? ""));
  };
  if (message.inReplyTo) {
    const named = await find(`internetMessageId eq ${literal(`<${message.inReplyTo}>`)}`);
    const original = named.find((one) => one.conversationId === message.threadKey) ?? (message.threadKey ? undefined : named[0]);
    if (original) return original.id;
  }
  return message.threadKey ? (await find(`conversationId eq ${literal(message.threadKey)}`))[0]?.id : undefined;
}

/** Makes sure the draft goes to exactly the people the mail names, under its subject, whatever making it added or left out. */
async function settle(client: GraphClient, id: string, draft: Draft, message: OutgoingMessage): Promise<void> {
  const changes: Record<string, unknown> = {};
  for (const [field, wanted] of [["toRecipients", message.to], ["ccRecipients", message.cc], ["bccRecipients", message.bcc]] as const) {
    if (!sameAddresses(draft[field], wanted)) changes[field] = wanted.map(({ name, email }) => ({ emailAddress: { address: email, ...(name && { name }) } }));
  }
  if ((draft.subject ?? "").trim() !== message.subject.trim()) changes.subject = message.subject;
  if (!Object.keys(changes).length) return;
  await client.request({ method: "PATCH", url: messageUrl(id), json: changes });
}

function sameAddresses(there: readonly Recipient[] | undefined, wanted: readonly Address[]): boolean {
  const list = (addresses: Array<string | undefined>) => [...new Set(addresses.map((address) => address?.trim().toLowerCase() ?? ""))].sort().join("\n");
  return list((there ?? []).map((one) => one.emailAddress?.address)) === list(wanted.map(({ email }) => email));
}

async function sendDraft(client: GraphClient, id: string): Promise<void> {
  let result: { value: void } | { failed: GraphAnswer };
  try {
    // Taken is taken: nothing that goes wrong with the rest of the answer may make it look otherwise.
    result = await client.read({ method: "POST", url: `${messageUrl(id)}/send`, once: true }, async (response) => void response.body?.cancel().catch(() => {}));
  } catch (error) {
    if (!(error instanceof OutcomeUnknown)) throw notSent(error, await discard(client, id));
    if (await wentOut(client, id)) return;
    throw new SendUnsure(error.message);
  }
  if ("failed" in result) throw notSent(errorOf(result.failed), await discard(client, id));
}

/** Whether a draft whose sending broke off was sent: then it is in Sent Items, or on its way there and nowhere. */
async function wentOut(client: GraphClient, id: string): Promise<boolean> {
  for (const wait of LOOKS_MS) {
    await client.sleep(wait);
    const answer = await client.answer({ method: "GET", url: messageUrl(id) + queryOf({ $select: "id,isDraft" }) }).catch(() => undefined);
    if (answer?.status === 404 || (answer && isOk(answer) && (answer.body as Draft | undefined)?.isDraft === false)) return true;
  }
  return false;
}

/** What is left in Outlook's Drafts folder of a mail that wasn't sent. */
type Left = "none" | "maybe" | "draft";

/** Deletes a draft that wasn't sent. */
async function discard(client: GraphClient, id: string): Promise<Left> {
  const answer = await client.answer({ method: "DELETE", url: messageUrl(id) }).catch(() => undefined);
  return answer !== undefined && (isOk(answer) || answer.status === 404) ? "none" : "draft";
}

/** Why a mail wasn't sent, for a person to read. A refused sign-in stays what it is, so the server asks for a new one. */
function notSent(error: unknown, left: Left): Error {
  if ((error as Error)?.name === SIGN_IN_REFUSED) return error as Error;
  const draft = left === "none" ? "" : ` A draft of it ${left === "maybe" ? "may be" : "is still"} in Outlook's Drafts folder.`;
  return new Error(`This mail wasn't sent. ${reasonFor(error)}${draft}`, { cause: error });
}

function reasonFor(error: unknown): string {
  if (error instanceof OutcomeUnknown) return `${error.message}. Try again.`;
  if (error instanceof GraphError) {
    if (error.status === 413 || hasCode(error, "ErrorMessageSizeExceeded", "ErrorAttachmentSizeLimitExceeded")) {
      return "It is larger than this mailbox may send.";
    }
    if (hasCode(error, "ErrorSendAsDenied")) return "Outlook doesn't let this account send from that address.";
    if (hasCode(error, "ErrorInvalidRecipients")) return "Outlook doesn't take one of its addresses.";
  }
  return (error as Error)?.message ?? String(error);
}
