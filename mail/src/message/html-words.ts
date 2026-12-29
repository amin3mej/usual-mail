/**
 * The words of sanitized mail HTML and where each stands, and the HTML written again with other words in their places
 * (`@usualmail/mail/words`), for a mail shown in another language: every tag, picture and link stays as it was, but for
 * the direction the text runs in, and what is put in is escaped, so it can add no markup. Reads HTML the sanitizer wrote,
 * in one pass, in linear time.
 */
import { Parser } from "htmlparser2";
import { boundedHtml } from "./html-depth.ts";

/** One stretch of words between two tags. */
export interface HtmlWords {
  /** The words, their entities read. */
  text: string;
  /** Where they stand in the HTML the words were read from (`HtmlText.html`), end excluded. */
  start: number;
  end: number;
  /** The line of the page they are on: words with the same number run on, with tags such as `<b>` between them. */
  line: number;
  /** Line breaks in them show as written (`<pre>`, or `white-space: pre…` on an element around them). */
  pre: boolean;
  /** Program code (`<code>` and the like), which is in no language. */
  code: boolean;
}

export interface HtmlText {
  /** The HTML the places count in. */
  html: string;
  words: HtmlWords[];
  /** The opening tags that say which way text runs (`dir`, or `direction` in a style), by where they stand. */
  directed: Array<{ start: number; end: number }>;
}

/** Elements whose words run on with what is around them; every other element starts a line and ends one. */
const INLINE = new Set([
  "a", "abbr", "acronym", "b", "bdi", "bdo", "big", "cite", "code", "del", "dfn", "em", "font", "i", "ins", "kbd", "mark",
  "q", "s", "samp", "small", "span", "strike", "strong", "sub", "sup", "time", "tt", "u", "var", "wbr",
]);
const CODE = new Set(["code", "kbd", "samp", "tt", "var"]);
/** Elements whose text is never shown. */
const HIDDEN = new Set(["style", "script", "title", "template"]);
/** Which way text runs, as the sanitizer writes the attribute, and in a style. */
const DIR = /( dir=")(?:ltr|rtl|auto)(")/i;
const DIRECTION = /(\bdirection\s*:\s*)(?:ltr|rtl)\b/gi;
/** A style that shows line breaks as written. */
const PRE_STYLE = /white-space\s*:\s*(?:pre|break-spaces)/i;

/** The words of the HTML, in order. */
export function htmlWords(source: string): HtmlText {
  const html = boundedHtml(source);
  const words: HtmlWords[] = [];
  const directed: HtmlText["directed"] = [];
  // What each open element is, so its closing tag undoes the same.
  const open: Array<{ pre: boolean; code: boolean; hidden: boolean }> = [];
  let line = 0;
  let pre = 0;
  let code = 0;
  let hidden = 0;
  let run: HtmlWords | undefined;
  const endRun = () => {
    if (run) words.push(run);
    run = undefined;
  };
  const parser = new Parser(
    {
      onopentag(name, attributes) {
        endRun();
        if (!INLINE.has(name)) line++;
        if (attributes.dir !== undefined || attributes.style?.includes("direction")) directed.push({ start: parser.startIndex, end: parser.endIndex + 1 });
        const of = { pre: name === "pre" || PRE_STYLE.test(attributes.style ?? ""), code: CODE.has(name), hidden: HIDDEN.has(name) };
        open.push(of);
        pre += Number(of.pre);
        code += Number(of.code);
        hidden += Number(of.hidden);
      },
      ontext(text) {
        if (hidden) return;
        // The parser gives one stretch in parts (an entity is one): they are one here.
        if (run && run.end === parser.startIndex) {
          run.text += text;
          run.end = parser.endIndex + 1;
          return;
        }
        endRun();
        run = { text, start: parser.startIndex, end: parser.endIndex + 1, line, pre: pre > 0, code: code > 0 };
      },
      onclosetag(name) {
        endRun();
        const of = open.pop();
        if (of) {
          pre -= Number(of.pre);
          code -= Number(of.code);
          hidden -= Number(of.hidden);
        }
        if (!INLINE.has(name)) line++;
      },
      oncomment: endRun,
    },
    { decodeEntities: true },
  );
  parser.write(html);
  parser.end();
  endRun();
  return { html, words, directed };
}

/**
 * The HTML with other words in some places, each escaped, for a language that runs `direction`. `texts` holds them by
 * their place in `words`; words it doesn't name stay as they are.
 */
export function withWords(read: HtmlText, texts: ReadonlyMap<number, string>, direction: "ltr" | "rtl"): string {
  const edits: Array<{ start: number; end: number; text: string }> = [];
  read.words.forEach((word, index) => {
    const text = texts.get(index);
    if (text !== undefined) edits.push({ start: word.start, end: word.end, text: escaped(text) });
  });
  for (const { start, end } of read.directed) {
    const tag = read.html.slice(start, end).replace(DIR, `$1${direction}$2`).replace(DIRECTION, `$1${direction}`);
    edits.push({ start, end, text: tag });
  }
  edits.sort((a, b) => a.start - b.start);
  const parts: string[] = [];
  let from = 0;
  for (const { start, end, text } of edits) {
    parts.push(read.html.slice(from, start), text);
    from = end;
  }
  parts.push(read.html.slice(from));
  const html = parts.join("");
  return direction === "rtl" ? `<div dir="rtl">${html}</div>` : html;
}

function escaped(text: string): string {
  return text.replace(/[&<>"]/g, (char) => (char === "&" ? "&amp;" : char === "<" ? "&lt;" : char === ">" ? "&gt;" : "&quot;"));
}
