/**
 * Searching the mailbox itself for mail the server doesn't hold (docs/contract-search.md), read-only. Words and the
 * filters Outlook's search language (KQL) has go to Graph's `$search`, which finds messages, newest first and at most
 * 1,000; the rest (unread, categories, Screening, archived, exact times) is judged here from what Graph says of each.
 * A search with nothing for `$search` goes through the mail newest first. Messages are put together by conversation.
 */
import type { Address, ProviderMessage, ProviderSearchHit, ProviderSearchPage, ProviderSearchQuery } from "@usualmail/core";
import { isOk, literal, pathOf, queryOf, type GraphClient } from "./client.ts";
import { append, hashOf, holds } from "./cursor.ts";
import type { FolderBook, Role } from "./folders.ts";
import { readAll, type Placed } from "./listing.ts";
import { STATE_FIELDS, type GraphMessage, type ReadContext } from "./messages.ts";
import { placementOf } from "./placement.ts";
import { secondsOf, timeOf } from "./time.ts";

export interface SearchContext extends ReadContext {
  book: FolderBook;
}

interface FoundMessage extends GraphMessage {
  subject?: string | null;
  bodyPreview?: string;
  hasAttachments?: boolean;
  from?: { emailAddress?: { name?: string | null; address?: string | null } } | null;
}

interface Page {
  value?: FoundMessage[];
  "@odata.nextLink"?: string;
}

const FIELDS = `${STATE_FIELDS},subject,from,bodyPreview,hasAttachments`;
const PAGE = 50;
/** Pages one search reads before it answers with what it has: filters judged here may let little through. */
const PAGES = 8;
/** Messages of one conversation read for a hit. */
const OF_ONE = 100;
/** The most messages a conversation is opened with. */
const LARGEST = 1000;
const DAY = 86_400;

/** Where the next page goes on: a page of Graph's, how far into it, and the conversations given already. */
interface Place {
  url: string;
  offset: number;
  given: string;
}

/** A word as KQL reads it: bare when it is letters and digits and no operator of its own, else in quotes. */
function word(text: string): string {
  const plain = text.replace(/["\\]/g, " ").replace(/\s+/g, " ").trim();
  return /^[\p{L}\p{N}]+$/u.test(plain) && !/^(?:AND|OR|NOT|NEAR|ONEAR|WORDS|XRANK)$/i.test(plain) ? plain : `"${plain}"`;
}

/**
 * The part of a search Graph's `$search` takes, or undefined when there is none. Every AND is written out: Microsoft's
 * reference takes two restrictions on one property with only a space between them for either of them.
 */
export function outlookQuery(query: ProviderSearchQuery): string | undefined {
  const holdsText = (term: string) => /[\p{L}\p{N}]/u.test(term);
  const wanted = [
    ...query.words.map(word),
    ...query.phrases.map((phrase) => `"${phrase.replace(/["\\]/g, " ").trim()}"`),
    ...(query.from ? [`from:${word(query.from)}`] : []),
    ...(query.to ? [`recipients:${word(query.to)}`] : []),
    ...(query.subject ?? "").split(/\s+/).filter(holdsText).map((text) => `subject:${word(text)}`),
    ...(query.hasAttachment !== undefined ? [`hasAttachments:${query.hasAttachment}`] : []),
  ].filter(holdsText);
  const unwanted = query.exclude.map(word).filter(holdsText).map((text) => `NOT ${text}`);
  if (!wanted.length && !unwanted.length) return undefined;
  // Whole days, one more on each side, since it isn't said in which time zone: the exact times are judged here.
  const after = secondsOf(query.after);
  const before = secondsOf(query.before);
  if (after !== undefined) wanted.push(`received>=${timeOf(after - DAY).slice(0, 10)}`);
  if (before !== undefined) wanted.push(`received<=${timeOf(before + DAY).slice(0, 10)}`);
  return [...(wanted.length ? [wanted.join(" AND ")] : []), ...unwanted].join(" ");
}

function firstPage(query: ProviderSearchQuery): string {
  const words = outlookQuery(query);
  if (words !== undefined) return `/me/messages${queryOf({ $search: `"${words.replace(/["\\]/g, "\\$&")}"`, $select: FIELDS, $top: PAGE })}`;
  const from = secondsOf(query.after);
  const before = secondsOf(query.before);
  const filter = [
    `receivedDateTime ge ${timeOf(from ?? 0)}`,
    ...(before === undefined ? [] : [`receivedDateTime le ${timeOf(before)}`]),
    ...(query.unread === undefined ? [] : [`isRead eq ${!query.unread}`]),
  ];
  return `/me/messages${queryOf({ $filter: filter.join(" and "), $orderby: "receivedDateTime desc", $select: FIELDS, $top: PAGE })}`;
}

export async function searchOutlook(
  context: SearchContext, query: ProviderSearchQuery, options: { page?: string; limit: number },
): Promise<ProviderSearchPage> {
  let place: Place | undefined = options.page === undefined ? { url: firstPage(query), offset: 0, given: "" } : readPlace(options.page);
  const found: Array<{ key: string; message: FoundMessage; role: Role }> = [];
  for (let pages = 0; place && found.length < options.limit && pages < PAGES; pages++) {
    const page: Page = await context.client.request<Page>({ method: "GET", url: place.url });
    const messages = page.value ?? [];
    let { offset, given }: Pick<Place, "offset" | "given"> = place;
    for (; offset < messages.length && found.length < options.limit; offset++) {
      const message = messages[offset]!;
      const key = message.conversationId || message.id;
      if (holds(given, hashOf(key))) continue;
      const role = await placeOf(context, message);
      if (role === null || !passes(context, query, message, role)) continue;
      given = append(given, hashOf(key), Infinity);
      found.push({ key, message, role });
    }
    const next = page["@odata.nextLink"];
    if (offset < messages.length) place = { url: place.url, offset, given };
    else place = next === undefined ? undefined : { url: pathOf(next), offset: 0, given };
  }
  const hits = await hitsOf(context, found);
  return { hits, ...(place && { next: Buffer.from(JSON.stringify([place.url, place.offset, place.given])).toString("base64url") }) };
}

/** What a message's folder means, or null for one a search leaves out: junk, deleted mail, drafts, what isn't synced. */
async function placeOf(context: SearchContext, message: GraphMessage): Promise<Role | null> {
  if (message.isDraft || message.parentFolderId === undefined) return null;
  const role = await context.book.roleOf(message.parentFolderId);
  return role === "spam" || role === "trash" ? null : role;
}

/** The filters Graph's search doesn't take, or takes only roughly. */
function passes(context: SearchContext, query: ProviderSearchQuery, message: FoundMessage, role: Role): boolean {
  const received = Date.parse(message.receivedDateTime ?? "");
  if (query.after !== undefined && received < Math.floor(Date.parse(query.after) / 1000) * 1000) return false;
  if (query.before !== undefined && received >= Date.parse(query.before)) return false;
  if (query.unread !== undefined && (message.isRead !== true) !== query.unread) return false;
  if (query.hasAttachment !== undefined && Boolean(message.hasAttachments) !== query.hasAttachment) return false;
  if (query.archived && role === "inbox") return false;
  if (!query.categories?.length && !query.screened) return true;
  const { category, categories, screened } = placementOf(role, message.categories ?? [], context.names);
  const filed = categories ?? (category ? [category] : []);
  return (!query.categories?.length || query.categories.some((wanted) => filed.includes(wanted))) && (!query.screened || screened);
}

/** Each conversation as it is shown: its newest message, how many there are, and whether any of it is in the inbox. */
async function hitsOf(context: SearchContext, found: ReadonlyArray<{ key: string; message: FoundMessage; role: Role }>): Promise<ProviderSearchHit[]> {
  const answers = await context.client.batch(found.map(({ key }) => ({
    method: "GET", url: `/me/messages${queryOf({ $filter: `conversationId eq ${literal(key)}`, $select: FIELDS, $top: OF_ONE })}`,
  })));
  return Promise.all(found.map(async ({ key, message, role }, index) => {
    const mail: Array<{ message: FoundMessage; role: Role }> = [];
    for (const one of isOk(answers[index]!) ? (answers[index]!.body as Page).value ?? [] : []) {
      const where = await placeOf(context, one);
      if (where !== null) mail.push({ message: one, role: where });
    }
    // Graph didn't list the conversation, or it changed meanwhile: what the search itself found.
    if (!mail.length) mail.push({ message, role });
    const ordered = oldestFirst(mail.map(({ message: one }) => one));
    const newest = ordered.at(-1)!;
    return {
      threadKey: key,
      subject: (ordered[0]!.subject ?? "").trim(),
      from: addressOf(newest),
      date: new Date(newest.receivedDateTime ?? 0).toISOString(),
      snippet: (message.bodyPreview ?? "").replace(/\s+/g, " ").trim(),
      hasAttachments: mail.some(({ message: one }) => one.hasAttachments === true),
      messageCount: mail.length,
      inInbox: mail.some(({ role: where }) => where === "inbox"),
    };
  }));
}

function oldestFirst<T extends GraphMessage>(messages: readonly T[]): T[] {
  return [...messages].sort((a, b) => Date.parse(a.receivedDateTime ?? "") - Date.parse(b.receivedDateTime ?? ""));
}

function addressOf(message: FoundMessage): Address {
  const email = (message.from?.emailAddress?.address ?? "").trim().toLowerCase();
  const name = (message.from?.emailAddress?.name ?? "").replace(/\s+/g, " ").trim();
  return name && name.toLowerCase() !== email ? { name, email } : { email };
}

/** A page token comes back from an app, so it may only name a page of this search, nothing else of Graph's. */
function readPlace(token: string): Place {
  try {
    const [url, offset, given] = JSON.parse(Buffer.from(token, "base64url").toString("utf8")) as unknown[];
    const isPage = typeof url === "string" && /^\/me\/messages\?[^#]*$/.test(url);
    const isOffset = Number.isSafeInteger(offset) && (offset as number) >= 0;
    if (isPage && isOffset && typeof given === "string" && /^(?:[\w-]{8})*$/.test(given)) return { url, offset: offset as number, given };
  } catch {
    // Said below.
  }
  throw new Error("This page of the search can't be read. Search again.");
}

/** Every message of a conversation as a sync sends it, oldest first, without junk, deleted mail and drafts. */
export async function fetchOutlookThread(context: SearchContext, threadKey: string): Promise<ProviderMessage[]> {
  const placed: Placed[] = [];
  let url: string | undefined = `/me/messages${queryOf({ $filter: `conversationId eq ${literal(threadKey)}`, $select: STATE_FIELDS, $top: OF_ONE })}`;
  for (let read = 0; url !== undefined && read < LARGEST; read += OF_ONE) {
    const page: Page = await context.client.request<Page>({ method: "GET", url });
    for (const message of page.value ?? []) {
      const role = await placeOf(context, message);
      if (role !== null) placed.push({ message, role });
    }
    const next = page["@odata.nextLink"];
    url = next === undefined ? undefined : pathOf(next);
  }
  const received = new Map(placed.map(({ message }) => [message.id, Date.parse(message.receivedDateTime ?? "") || 0]));
  const { upserted } = await readAll(context, placed);
  // Graph's times are whole seconds: of two in the same second, an answer names more mail than what it answers.
  return upserted.sort((a, b) => received.get(a.ref)! - received.get(b.ref)! || a.references.length - b.references.length);
}
