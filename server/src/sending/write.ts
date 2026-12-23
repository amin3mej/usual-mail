// What a mail says as it goes out (docs/contract-sending.md, "What goes out"): the person's plain words, the inbox's
// signature, and the mail being answered or passed on, as plain text and as the same in HTML. The HTML is made here from
// escaped text and the stored mail's sanitized HTML; nothing a person typed is ever read as markup.

import { MAX_SHOWN_HTML_LENGTH, type Address } from "@usualmail/core";
import { rewritePictures } from "@usualmail/mail/pictures";
import { modelText } from "../ai/text.ts";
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

const LINK = /\bhttps?:\/\/[^\s<>"]+|\b[\w.+-]+@[a-z\d](?:[a-z\d-]*[a-z\d])?(?:\.[a-z\d](?:[a-z\d-]*[a-z\d])?)+\b/gi;

/** A line of plain text as HTML: escaped, its web and mail addresses as links, its runs of spaces kept. */
function lineHtml(line: string): string {
  let out = "";
  let at = 0;
  const plain = (text: string) => escapeHtml(text).replace(/^ | {2,}/g, (run) => "&nbsp;".repeat(run.length - 1) + (run.length > 1 ? " " : "&nbsp;"));
  for (const match of line.matchAll(LINK)) {
    // A full stop, a comma or a closing bracket after an address isn't part of it.
    let found = match[0].replace(/[.,;:!?'"\]]+$/, "");
    if (found.endsWith(")") && !found.includes("(")) found = found.replace(/\)+$/, "");
    if (!found) continue;
    const href = /^https?:/i.test(found) ? found : `mailto:${found}`;
    out += `${plain(line.slice(at, match.index))}<a href="${escapeHtml(href)}">${escapeHtml(found)}</a>`;
    at = match.index + found.length;
  }
  return out + plain(line.slice(at));
}

/** Plain text as HTML: a paragraph per block of lines, the direction of each read from its own words. */
export function textHtml(text: string): string {
  const blocks = lines(text).replace(/\s+$/, "").split(/\n{2,}/);
  return blocks.filter((block, index) => block !== "" || index > 0)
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

/** A stored mail's own text: its text part, or its HTML's where that is missing or a stub (as the AI and snippets read it). */
function mailText(message: MessageRow): string {
  return lines(modelText(message.text, message.html)).trim();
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
  const body = lines(mail.body).replace(/\s+$/, "");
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
