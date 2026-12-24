/**
 * The Outlook provider: Microsoft 365 and Outlook.com mailboxes over Microsoft Graph. It works as the Gmail provider
 * does, with labels beside the inbox (Outlook's categories) and refs that never change (Graph's immutable ids). It has
 * no `watch`: Graph's notifications need a public address the server may not have, so the server polls `sync`. What it
 * relies on of Microsoft's, and what of that isn't proved yet, is in docs/agents/mail-outlook.md.
 */
import type { MailProvider, OutlookCredentials, ProviderOptions } from "@usualmail/core";
import { resolveNames } from "../names.ts";
import { checkLimit, checkSince } from "../options.ts";
import { checkPositive, Gate, gateOf, realClock, type Clock, type FetchLike, type MessageGate } from "../web-api.ts";
import { applyOutlook } from "./apply.ts";
import { GraphClient, hasCode, isOk } from "./client.ts";
import { FolderBook, folderError } from "./folders.ts";
import { DEFAULT_TUNING, type SyncContext, type Tuning } from "./listing.ts";
import { readAttachment } from "./messages.ts";
import { fetchOutlookThread, searchOutlook } from "./search.ts";
import { sendOutlook } from "./send.ts";
import { Slots } from "./slots.ts";
import { DEFAULT_OUTLOOK_LIMIT, syncOutlook } from "./sync.ts";
import { TokenKeeper } from "./token.ts";

export interface OutlookProviderOptions extends ProviderOptions, Partial<Tuning> {
  /** Defaults to the global fetch. Tests pass a fake of Microsoft's services. */
  fetch?: FetchLike;
  /** Time and waiting, replaceable in tests. */
  clock?: Clock;
  /** Retries after Microsoft asked to slow down, or had a problem of its own. Default 6. */
  maxRetries?: number;
  /** Per-request timeout; a request that carries a whole message or file has five minutes at least. Default 60 s. */
  timeoutMs?: number;
  /**
   * A message whose MIME is larger than this many bytes is read from Graph's fields instead, without its files' bytes,
   * and with its text only when that isn't larger too. The size isn't known before, so up to this much of such a message
   * is read for nothing. Default 8 MiB; a host with little memory lowers it (`OUTLOOK_SMALL_MEMORY`: 2 MiB).
   */
  largeMessageBytes?: number;
  /**
   * Messages read and converted at once, across sync, opening a conversation and attachments; each holds at most one
   * message (or attachment) in memory. Default 4, as many as requests at once; `OUTLOOK_SMALL_MEMORY` has 2. Ignored
   * when `gate` is given.
   */
  messageConcurrency?: number;
  /** The slots this provider takes turns in, from `createGate`, shared with a host's other Gmail and Outlook inboxes. */
  gate?: MessageGate;
}

/** The limits for a host with little memory, such as a Cloudflare Worker's 128 MB; the reasons are `GMAIL_SMALL_MEMORY`'s. */
export const OUTLOOK_SMALL_MEMORY = { largeMessageBytes: 2 * 1024 * 1024, messageConcurrency: 2 } as const satisfies OutlookProviderOptions;

const LARGE_MESSAGE_BYTES = 8 * 1024 * 1024;

interface Account {
  address: string;
  name?: string;
}

export function createOutlookProvider(credentials: unknown, options: OutlookProviderOptions = {}): MailProvider {
  const creds = checkOutlookCredentials(credentials);
  checkSince(options.since);
  const clock = options.clock ?? realClock;
  const shared = {
    fetch: options.fetch ?? ((input: string, init: RequestInit) => fetch(input, init)),
    clock,
    maxRetries: options.maxRetries ?? 6,
    timeoutMs: options.timeoutMs ?? 60_000,
  };
  const token = new TokenKeeper(creds, { ...shared, onRefreshToken: options.onRefreshToken });
  const client = new GraphClient({ ...shared, token, slots: new Slots(clock) });
  const context: SyncContext = {
    client,
    book: new FolderBook(client),
    names: resolveNames(options),
    limits: {
      largeMessageBytes: checkPositive(options.largeMessageBytes ?? LARGE_MESSAGE_BYTES, "largeMessageBytes"),
      gate: options.gate ? gateOf(options.gate) : new Gate(checkPositive(options.messageConcurrency ?? 4, "messageConcurrency", true)),
    },
    restored: new Set(),
    since: options.since === undefined ? undefined : Math.floor(Date.parse(options.since) / 1000),
    tuning: {
      folderRefreshMs: options.folderRefreshMs ?? DEFAULT_TUNING.folderRefreshMs,
      filterCap: options.filterCap ?? DEFAULT_TUNING.filterCap,
      foldersPerVisit: options.foldersPerVisit ?? DEFAULT_TUNING.foldersPerVisit,
    },
  };
  let account: Promise<Account> | undefined;
  const ownAccount = () => {
    account ??= readAccount(client).catch((error) => {
      account = undefined;
      throw error;
    });
    return account;
  };

  return {
    kind: "outlook",

    connection() {
      return { kind: "outlook", clientId: creds.clientId, tenant: creds.tenant };
    },

    async verify() {
      const { address } = await ownAccount();
      // An account can be there without a mailbox: a person of an organisation without a licence for one, or a guest.
      const inbox = await client.answer({ method: "GET", url: "/me/mailFolders/inbox?$select=id" });
      if (inbox.status === 404 || hasCode(inbox, "MailboxNotEnabledForRESTAPI", "ErrorNonExistentMailbox")) {
        throw new Error(
          `Microsoft says ${address} has no mailbox that Usual Mail can read. Outlook.com and Microsoft 365 mailboxes work; one kept on an organisation's own server doesn't.`,
        );
      }
      if (!isOk(inbox)) throw folderError(inbox);
      return { address };
    },

    sync(cursor, syncOptions) {
      const told = { ...context, ...(syncOptions?.onProgress && { onProgress: syncOptions.onProgress }) };
      return syncOutlook(told, cursor, checkLimit(syncOptions?.limit, DEFAULT_OUTLOOK_LIMIT));
    },

    fetchAttachment(ref, attachmentId) {
      return readAttachment(context, ref, attachmentId);
    },

    apply(ops) {
      return applyOutlook(context, ops);
    },

    send(message) {
      return sendOutlook(client, message);
    },

    // Only its own: Graph names a work account's other addresses (`proxyAddresses`), not whether it may send from them.
    async sendAddresses() {
      const { address, name } = await ownAccount();
      return [{ email: address, ...(name && { name }) }];
    },

    search(query, searchOptions) {
      const { page } = searchOptions;
      return searchOutlook(context, query, { limit: checkLimit(searchOptions.limit, 10), ...(page !== undefined && { page }) });
    },

    fetchThread(threadKey) {
      return fetchOutlookThread(context, threadKey);
    },

    async close() {
      // Nothing is held open between calls.
    },
  };
}

/** The account's own address: its mail address, else the name it signs in with. */
async function readAccount(client: GraphClient): Promise<Account> {
  const me = await client.request<{ mail?: string | null; userPrincipalName?: string | null; displayName?: string | null } | undefined>({
    method: "GET", url: "/me?$select=mail,userPrincipalName,displayName",
  });
  const address = [me?.mail, me?.userPrincipalName].map((one) => one?.trim().toLowerCase() ?? "")
    // A guest's sign-in name ("name_company.example#EXT#@…") is no address.
    .find((one) => /^[^\s@]+@[^\s@]+$/.test(one) && !one.includes("#"));
  if (!address) throw new Error("Microsoft doesn't say which mail address this account has, so it can't be connected.");
  const name = me?.displayName?.trim();
  return { address, ...(name && { name }) };
}

function checkOutlookCredentials(value: unknown): OutlookCredentials & { tenant: string } {
  const creds = value as Partial<OutlookCredentials> | undefined;
  for (const key of ["clientId", "refreshToken"] as const) {
    if (typeof creds?.[key] !== "string" || !creds[key]) throw new Error(`Outlook credentials need ${key}.`);
  }
  if (creds!.clientSecret !== undefined && typeof creds!.clientSecret !== "string") throw new Error("Outlook credentials have a clientSecret that isn't text.");
  const tenant = creds!.tenant || "common";
  // It becomes part of the address the refresh token is sent to.
  if (typeof tenant !== "string" || !/^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$/.test(tenant)) {
    throw new Error("Outlook credentials have a tenant that isn't an id, a domain, common, organizations or consumers.");
  }
  return { ...(creds as OutlookCredentials), tenant };
}
