// The app that asks to be connected, as its maker describes it (docs/contract-agents.md, "Connecting an assistant"): the
// document whose address is the app's `client_id` (a client id metadata document, as the Model Context Protocol asks
// for). Whoever holds that address is who the app is. The name inside proves nothing: anybody may write any name there.

import { ServiceError, type AgentApp } from "@usualmail/core";
import * as v from "valibot";
import type { Ctx } from "../service/context.ts";
import { errorMessage } from "../util.ts";

/** What the host's fetcher of the web is asked for (`Host.webDocument`). */
export const DOCUMENT_REQUEST = { accept: "application/json", maxBytes: 65_536, maxRedirects: 0, totalTimeoutMs: 5_000 };

/** The longest address taken, the app's own or the one its answer goes to. */
export const ADDRESS_MAX = 2_048;
const NAME_MAX = 80;

/** Who runs the hosts of the assistants people know: where Claude's, Claude Code's and ChatGPT's documents are. */
const COMPANIES: Readonly<Record<string, string>> = { "claude.ai": "Anthropic", "chatgpt.com": "OpenAI" };

const DocumentSchema = v.object({
  client_id: v.string(),
  client_name: v.string(),
  redirect_uris: v.pipe(v.array(v.string()), v.minLength(1)),
});

/** The app, and the addresses it says an answer may go to. */
export interface AppDocument {
  app: Omit<AgentApp, "returnsTo">;
  redirects: readonly string[];
}

/** Reads the app's document and checks that it is about this app; `invalid`, in words for the page, when it isn't. */
export async function readApp(ctx: Ctx, clientId: string): Promise<AppDocument> {
  const url = appAddress(clientId);
  if (!url) throw new ServiceError("invalid", "The app didn't say who it is with the https address of a document about itself, which this server needs.");
  if (!ctx.host.webDocument) throw new ServiceError("invalid", "This server connects no assistants.");
  const bytes = await ctx.host.webDocument(clientId).catch((error) => {
    throw new ServiceError("invalid", `Couldn't read what ${url.host} says about this app: ${errorMessage(error)}. Try again from the app.`);
  });
  const document = parse(bytes);
  if (!document || document.client_id !== clientId) {
    throw new ServiceError("invalid", `What ${url.host} says about this app isn't about this app, so there is no telling who is asking.`);
  }
  const company = COMPANIES[url.host];
  return {
    app: { id: clientId, name: nameOf(document.client_name) || url.host, host: url.host, ...(company && { company }) },
    redirects: document.redirect_uris,
  };
}

/**
 * The `client_id` as an address, or null: https with a path, and written the one way an address is written, so that
 * comparing it letter by letter is comparing it (no `..`, no upper-case host, no `:443`); no login and no fragment.
 */
function appAddress(clientId: string): URL | null {
  if (clientId.length > ADDRESS_MAX) return null;
  const url = parseUrl(clientId);
  const plain = url?.protocol === "https:" && url.href === clientId && url.pathname !== "/" && !url.username && !url.password && !url.hash;
  return plain ? url : null;
}

function parse(bytes: Uint8Array): v.InferOutput<typeof DocumentSchema> | null {
  try {
    const result = v.safeParse(DocumentSchema, JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes)));
    return result.success ? result.output : null;
  } catch {
    return null;
  }
}

/** One short line, without what can't be seen or turns the text round. */
function nameOf(text: string): string {
  return text.replace(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]+/gu, " ").replace(/\s+/g, " ").trim().slice(0, NAME_MAX).trim();
}

/**
 * Where the answer goes, for the page to say: its host, or "localhost" for an app on the person's own computer. Null when
 * the app's document doesn't name this address. An app on a computer listens on whichever port is free, so there the port
 * may differ (RFC 8252, section 7.3); anything else has to be the same letter by letter.
 */
export function returnsTo(document: AppDocument, redirectUri: string): string | null {
  const url = redirectUri.length > ADDRESS_MAX ? null : parseUrl(redirectUri);
  if (!url || url.username || url.password || url.hash) return null;
  if (url.protocol === "https:") return document.redirects.includes(redirectUri) ? url.host : null;
  if (!isLoopback(url)) return null;
  const same = document.redirects.some((known) => {
    const one = parseUrl(known);
    return one !== null && isLoopback(one) && one.hostname === url.hostname && one.pathname === url.pathname && one.search === url.search;
  });
  return same ? "localhost" : null;
}

const isLoopback = (url: URL): boolean => url.protocol === "http:" && ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname);

function parseUrl(text: string): URL | null {
  try {
    return new URL(text);
  } catch {
    return null;
  }
}
