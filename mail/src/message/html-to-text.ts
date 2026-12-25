/**
 * Plain text from HTML, for messages that have no text part, and for the text beside the HTML of a mail that is quoted
 * or passed on (`@usualmail/mail/text`). Keeps paragraphs and line breaks, list bullets and table cells apart, drops
 * everything that isn't shown (head, style, script).
 */
import { Parser } from "htmlparser2";
import { boundedHtml } from "./html-depth.ts";

const HIDDEN = new Set(["head", "style", "script", "title", "template", "noscript", "xml", "svg", "math"]);
const BLOCK = new Set([
  "address", "article", "aside", "blockquote", "center", "dd", "details", "dl", "dt", "div", "fieldset",
  "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "main",
  "nav", "ol", "p", "pre", "section", "summary", "table", "tbody", "tfoot", "thead", "ul",
]);

export interface TextOptions {
  /** Writes a link's address after its words ("the plan <https://docs.example/d/1>"), unless the words are the address. */
  links?: boolean;
}

export function htmlToText(html: string, options: TextOptions = {}): string {
  const out: string[] = [];
  let hidden = 0;
  let pre = 0;
  // One link at a time, as browsers read them: a second one that opens inside the first ends it.
  let link: { address: string; at: number } | undefined;
  const lineBreak = (count: number) => out.push(count === 2 ? "\n\n" : "\n");
  const endLink = () => {
    if (link) writeAddress(out, link.at, link.address);
    link = undefined;
  };

  const parser = new Parser(
    {
      onopentag(name, attributes) {
        if (HIDDEN.has(name)) hidden++;
        if (hidden) return;
        if (name === "pre") pre++;
        if (name === "a" && options.links) {
          endLink();
          const address = linkAddress(attributes.href);
          if (address) link = { address, at: out.length };
        } else if (name === "br") lineBreak(1);
        else if (name === "li") out.push("\n- ");
        else if (name === "tr") lineBreak(1);
        else if (name === "td" || name === "th") out.push(" ");
        else if (name === "hr") out.push("\n---\n");
        else if (BLOCK.has(name)) lineBreak(2);
      },
      ontext(text) {
        if (hidden) return;
        out.push(pre ? text : text.replace(/[ \t\r\n\f\u00a0]+/g, (space) => (space.includes("\u00a0") ? "\u00a0" : " ")));
      },
      onclosetag(name) {
        if (HIDDEN.has(name)) {
          hidden = Math.max(0, hidden - 1);
          return;
        }
        if (hidden) return;
        if (name === "a") endLink();
        if (name === "pre") pre = Math.max(0, pre - 1);
        if (BLOCK.has(name)) lineBreak(2);
      },
    },
    { decodeEntities: true },
  );
  parser.write(boundedHtml(html));
  parser.end();
  return tidy(out.join(""));
}

/** The address of a link as text can carry it, between "<" and ">": a web link whole, a mail link's address alone. */
function linkAddress(href: string | undefined): string | undefined {
  const address = (href ?? "").trim().replace(/[\t\r\n]+/g, "");
  if (/^mailto:/i.test(address)) return /^mailto:([^?<>\s]+)/i.exec(address)?.[1];
  if (!/^https?:\/\//i.test(address)) return undefined;
  return address.replace(/[ <>]/g, (char) => (char === " " ? "%20" : char === "<" ? "%3C" : "%3E"));
}

/** Writes a link's address right after its last words. Nothing for a link without words, or whose words are the address. */
function writeAddress(out: string[], from: number, address: string): void {
  let last = out.length - 1;
  while (last >= from && !out[last]!.trim()) last--;
  if (last < from) return;
  const bare = (text: string) => text.trim().toLowerCase().replace(/^https?:\/\//, "").replace(/\/$/, "");
  if (bare(out.slice(from, last + 1).join("")) === bare(address)) return;
  const words = out[last]!.trimEnd();
  out[last] = `${words} <${address}>${out[last]!.slice(words.length)}`;
}

function tidy(text: string): string {
  return text
    .replace(/\u00a0/g, " ")
    .split("\n")
    .map((line) => line.trim())
    .join("\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}
