// What a mail says as it goes out (docs/contract-sending.md, "What goes out"): the person's plain words, the inbox's
// signature, and the mail being answered or passed on, as plain text and as the same in HTML. The HTML is made here from
// escaped text and the stored mail's sanitized HTML; nothing a person typed is ever read as markup. A stranger's mail runs
// through every pattern here as it came, so each reads a text once, whatever it holds.

import { MAX_SHOWN_HTML_LENGTH, type Address } from "@usualmail/core";
import { rewritePictures } from "@usualmail/mail/pictures";
import { htmlToText } from "@usualmail/mail/text";
import { isHtmlSource, isStubText } from "../ai/text.ts";
import type { MessageRow } from "../db/index.ts";
import { TRACKER_READ } from "../pictures/present.ts";
import { trackers } from "../pictures/trackers.ts";

export interface Words {
  text: string;
  html: string;
}

export interface MailToWrite {
  body: string;
  signature: string;
  /** The mail answered, quoted under the words. */
  quote?: MessageRow;
  /** The mail passed on, after the words. */
  forward?: MessageRow;
  /** The time zone the quoted mail's date is written in. */
  tz: string;
}

const lines = (text: string): string => text.replace(/\r\n?/g, "\n");

export function escapeHtml(text: string): string {
  return text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}

/**
 * A web link, up to a space, a quote or an angle bracket, or a mail address. An address starts only where none of its
 * characters stands before, and each part of it is bounded, so a megabyte of "a.a.a" is read once.
 */
const LINK = /\bhttps?:\/\/[^\s<>"]+|(?<![\w.+-])[\w.+-]{1,64}@[a-z\d](?:[a-z\d-]{0,61}[a-z\d])?(?:\.[a-z\d](?:[a-z\d-]{0,61}[a-z\d])?){1,20}\b/gi;
/** What a sentence puts right after a link or an address; a closing bracket too, unless one opens inside it. */
const AFTER_LINK = ".,;:!?'\"]";

/** The link or address in what LINK found, without the punctuation around it; undefined when that leaves none ("https://."). */
function linkIn(found: string): { start: number; end: number; href: string } | undefined {
  const web = /^https?:\/\//i.exec(found)?.[0];
  let start = 0;
  while (!web && ".+-".includes(found[start]!)) start++;
  const opens = found.includes("(");
  let end = found.length;
  while (end > start && (AFTER_LINK.includes(found[end - 1]!) || (!opens && found[end - 1] === ")"))) end--;
  const link = found.slice(start, end);
  if (web ? link.length <= web.length : link.startsWith("@")) return undefined;
  return { start, end, href: web ? link : `mailto:${link}` };
}

/** Each tab as the spaces up to the next eighth column, which is where plain text is shown to go on. */
function withoutTabs(line: string): string {
  return line.split("\t").reduce((out, part) => `${out}${" ".repeat(8 - (out.length % 8))}${part}`);
}

/** A line of plain text as HTML: escaped, its web and mail addresses as links, its runs of spaces kept. */
function lineHtml(text: string): string {
  const line = withoutTabs(text);
  let out = "";
  let at = 0;
  const plain = (to?: number) => escapeHtml(line.slice(at, to))
    .replace(at === 0 ? /^ | {2,}/g : / {2,}/g, (run) => "&nbsp;".repeat(run.length - 1) + (run.length > 1 ? " " : "&nbsp;"));
  for (const { 0: found, index } of line.matchAll(LINK)) {
    const link = linkIn(found);
    if (!link) continue;
    out += `${plain(index + link.start)}<a href="${escapeHtml(link.href)}">${escapeHtml(found.slice(link.start, link.end))}</a>`;
    at = index + link.end;
  }
  return out + plain();
}

/** A text longer than this goes out as one block: a tag for each of its lines could make it many times as long. */
const LONG_TEXT = 200_000;

/** Plain text as HTML: a paragraph per block of lines, the direction of each read from its own words. */
export function textHtml(text: string): string {
  const own = lines(text).trimEnd();
  if (own.length > LONG_TEXT) return `<pre dir="auto" style="margin:0;font:inherit;white-space:pre-wrap">${escapeHtml(own)}</pre>`;
  return own.split(/\n{2,}/).filter((block, index) => block !== "" || index > 0)
    .map((block) => `<p dir="auto" style="margin:0 0 1em">${block.split("\n").map(lineHtml).join("<br>") || "<br>"}</p>`).join("\n");
}

/** "22 December 2026 at 10:12", in the time zone given (one that isn't a zone reads as UTC, and says so). */
export function writtenDate(ms: number, tz: string): string {
  const parts = (zone: string) => Object.fromEntries(new Intl.DateTimeFormat("en-GB", {
    day: "numeric", month: "long", year: "numeric", hour: "2-digit", minute: "2-digit", hourCycle: "h23", timeZone: zone,
  }).formatToParts(new Date(ms)).map((part) => [part.type, part.value]));
  let zone = tz;
  let p: Record<string, string>;
  try {
    p = parts(tz);
  } catch {
    zone = "UTC";
    p = parts(zone);
  }
  return `${p.day} ${p.month} ${p.year} at ${p.hour}:${p.minute}${zone === "UTC" ? " UTC" : ""}`;
}

function addressWords(address: Address): string {
  return address.name && address.name.toLowerCase() !== address.email.toLowerCase() ? `${address.name} <${address.email}>` : address.email;
}

const CID_PICTURE = /<img\b[^>]*\ssrc="cid:[^"]*"[^>]*>/gi;
const CID_SOURCE = /\ssrc="cid:([^"]*)"/gi;

/** The Content-IDs of the pictures this HTML shows from the mail itself. */
export function shownPictures(html: string): Set<string> {
  const unescape = (text: string) => text.replace(/&quot;/g, '"').replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");
  return new Set([...html.matchAll(CID_SOURCE)].map((match) => {
    const id = unescape(match[1]!);
    try {
      return decodeURIComponent(id);
    } catch {
      return id;
    }
  }));
}

/**
 * A stored mail's own words, to go out again as text: its text part as it came, so its links, indentation and columns
 * stay whole. Made from its HTML instead, each link's address after its words, where the text part is missing, a stub or
 * HTML source, or says what the HTML says without its links (as a mail that came without a text part is stored).
 */
function mailText({ text, html }: MessageRow): string {
  if (text && isHtmlSource(text)) return htmlToText(html ?? text, { links: true });
  const own = lines(text ?? "").replace(/^(?:[ \t]*\n)+/, "").trimEnd();
  if (!html) return own;
  const linked = htmlToText(html, { links: true });
  if (!own || isStubText(text, html)) return linked || own;
  const words = (from: string) => from.replace(/\s+/g, "");
  const plain = htmlToText(html);
  return linked !== plain && words(own) === words(plain) ? linked : own;
}

/**
 * A stored mail's HTML to go out again: sanitized when it was stored, its trackers and hidden pictures taken out, the
 * pictures it takes from the web left as they are. Its text as HTML when it has none, or more than is ever shown.
 */
function mailHtml(message: MessageRow, keepOwnPictures: boolean): string {
  const html = message.html;
  if (!html || html.length > MAX_SHOWN_HTML_LENGTH) return textHtml(mailText(message));
  const out = rewritePictures(html, (picture) =>
    picture.tiny || trackers.match(picture.url.slice(0, TRACKER_READ)) ? { kind: "remove" } : { kind: "keep" });
  const written = keepOwnPictures ? out : out.replace(CID_PICTURE, "");
  return written.trim() ? written : textHtml(mailText(message));
}

/** The whole mail, in both forms. */
export function writeMail(mail: MailToWrite): Words {
  const body = lines(mail.body).trimEnd();
  const signature = lines(mail.signature).trim();
  const text = [body];
  const html = [textHtml(body)];
  if (signature) {
    text.push(`-- \n${signature}`);
    html.push(`<div dir="auto" style="margin:0 0 1em">-- <br>${signature.split("\n").map(lineHtml).join("<br>")}</div>`);
  }
  if (mail.quote) {
    const line = `On ${writtenDate(mail.quote.date, mail.tz)}, ${addressWords(mail.quote.from)} wrote:`;
    text.push(`${line}\n${mailText(mail.quote).split("\n").map((l) => (l.startsWith(">") ? `>${l}` : l ? `> ${l}` : ">")).join("\n")}`);
    html.push(`<div style="margin:0 0 .5em">${escapeHtml(line)}</div>\n`
      + `<blockquote type="cite" style="margin:0 0 0 .8ex;border-left:1px solid #cccccc;padding-left:1ex">${mailHtml(mail.quote, false)}</blockquote>`);
  }
  if (mail.forward) {
    const of = mail.forward;
    const head: Array<[string, string]> = [
      ["From", addressWords(of.from)],
      ["Date", writtenDate(of.date, mail.tz)],
      ["Subject", of.subject],
      ["To", of.to.map(addressWords).join(", ")],
      ...(of.cc.length ? [["Cc", of.cc.map(addressWords).join(", ")] as [string, string]] : []),
    ];
    text.push(`---------- Forwarded message ----------\n${head.map(([name, value]) => `${name}: ${value}`).join("\n")}\n\n${mailText(of)}`);
    html.push(`<div style="margin:0 0 1em">---------- Forwarded message ----------<br>${head.map(([name, value]) => `${name}: ${escapeHtml(value)}`).join("<br>")}</div>\n`
      + `<div>${mailHtml(of, true)}</div>`);
  }
  return { text: text.filter((part, index) => part !== "" || index > 0).join("\n\n"), html: html.filter(Boolean).join("\n") };
}
