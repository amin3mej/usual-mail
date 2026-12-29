// A message's words taken apart for a translation and put back (docs/contract-translating.md, "What stays as it is").
// Each line of the mail becomes a line of pieces: the words between two tags, two links or two line breaks, each with a
// number. What isn't words stays on the server: a link and an email address are only named in the line, and program code
// isn't sent. The answer's pieces go back where theirs stood, so no tag, picture or link is ever the model's. Pure, and
// in time linear in the message's length.

import { ADDRESS_STAND_IN, TRANSLATE_TEXT_LIMIT } from "@usualmail/core";
import { htmlWords, withWords } from "@usualmail/mail/words";
import { addressesIn } from "../ai/addresses.ts";
import { DATA_TAG } from "../ai/prompt.ts";
import { INVISIBLE } from "../ai/text.ts";

/** What stands for a link in a line; an email address is ADDRESS_STAND_IN, as in every request. */
export const LINK_STAND_IN = "[link]";
/** How much one request asks to have translated: a few seconds of a small model's writing. */
export const CHUNK = 3_000;
/** What a piece costs beside its words, in characters: its number and its marks. */
const PIECE_COST = 20;
/** The longest piece: a longer one is cut where a sentence or a word ends. */
const PIECE_MAX = 1_000;
/** How much of what stays is shown for the words around it (a number, a sign). */
const SHOWN_MAX = 40;

/** A line as a request carries it: each piece with its number, and what stays between them as it is. */
export type SentLine = Array<[number, string] | string>;

interface Part {
  /** As the message has it. */
  text: string;
  /** Its number, when its words are translated. */
  id?: number;
  /** What is sent for it; "" for what isn't mentioned. */
  sent: string;
}

/** A stretch of the message between two tags, or a line of a mail without HTML. */
interface Stretch {
  parts: Part[];
  line: number;
  /** A line break follows it on the page, though its words may run on. */
  breaks?: boolean;
}

export interface MailPieces {
  /** The lines to translate, in requests of about `CHUNK` characters. */
  chunks: SentLine[][];
  /** Something was left out for its length. */
  cut: boolean;
  /** The message with the pieces it is given in their places; those it isn't given stay as they were. */
  write(pieces: ReadonlyMap<number, string>): string;
}

const LINK = /\b(?:https?:\/\/|www\.)[^\s<>"'`]+/gi;
/** Punctuation a sentence puts right after a link. */
const AFTER_LINK = new Set(").,;:!?]}'\"");
const LETTER = /\p{L}/u;
/** What a line of a mail without HTML starts with beside its words: the ">" of a quote, and a list's sign. */
const LINE_SIGNS = /^(?:\s*>)*\s*((?:[-*•–]|\d{1,3}[.)])\s+)?/;
/** Scripts that put no space between words. */
const UNSPACED = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Thai}\p{Script=Lao}\p{Script=Khmer}\p{Script=Myanmar}]/u;
const WORD_CHAR = /[\p{L}\p{N}]/u;
/** Signs that end words, and those a space comes after in the scripts that have them. */
const CLOSES = /^[.,)…]/;
const SPACE_AFTER = /[.,;:!?)]/;

/** The pieces of a message's HTML, for a language that runs `direction`. Numbers count from `first`. */
export function htmlPieces(html: string, direction: "ltr" | "rtl", first = 1): MailPieces {
  const read = htmlWords(html);
  const reader = new Reader(first);
  // Words in `<pre>` hold several lines: each line of theirs is a line here too.
  const stretches = read.words.map((word) => reader.stretch(word.text, { line: word.line, code: word.code, pre: word.pre }));
  return {
    ...reader.chunks(stretches),
    write: (pieces) => {
      const texts = new Map<number, string>();
      written(stretches, pieces).forEach((text, index) => {
        if (text !== null) texts.set(index, text);
      });
      return withWords(read, texts, direction);
    },
  };
}

/** The pieces of a mail without HTML: the lines of a paragraph run on. */
export function textPieces(text: string, first = 1): MailPieces {
  const reader = new Reader(first);
  let paragraph = 0;
  let wordless = false;
  const lines = text.split("\n");
  const stretches = lines.map((line) => {
    const signs = LINE_SIGNS.exec(line)!;
    // A line without words stands alone between two paragraphs, and an entry of a list starts one.
    const before = wordless;
    wordless = !LETTER.test(line);
    if (signs[1] || wordless || before) paragraph++;
    return { ...reader.stretch(line, { line: paragraph, signs: signs[0].length }), breaks: true };
  });
  return {
    ...reader.chunks(stretches),
    write: (pieces) => written(stretches, pieces).map((line, index) => line ?? lines[index]!).join("\n"),
  };
}

/** Numbers the pieces of a message as it reads them. */
class Reader {
  #next: number;

  constructor(first: number) {
    this.#next = first;
  }

  /** `signs`: how many characters at its start are a quote's or a list's, which stay and aren't sent. */
  stretch(text: string, on: { line: number; code?: boolean; pre?: boolean; signs?: number }): Stretch {
    if (on.code) return { parts: [{ text, sent: readable(text).slice(0, SHOWN_MAX) }], line: on.line };
    const signs = on.signs ?? 0;
    const parts: Part[] = signs ? [{ text: text.slice(0, signs), sent: "" }] : [];
    const words = (from: number, to: number) => {
      for (const piece of cutLong(text.slice(from, to), on.pre ?? false)) {
        const clean = readable(piece);
        parts.push(LETTER.test(clean) ? { text: piece, id: this.#next++, sent: clean } : { text: piece, sent: clean.slice(0, SHOWN_MAX) });
      }
    };
    let from = signs;
    for (const { start, end, sent } of standing(text)) {
      if (start < from) continue;
      if (start > from) words(from, start);
      parts.push({ text: text.slice(start, end), sent });
      from = end;
    }
    if (from < text.length) words(from, text.length);
    return { parts, line: on.line };
  }

  /** The lines with words in them, in requests of about `CHUNK` characters, up to TRANSLATE_TEXT_LIMIT in all. */
  chunks(stretches: readonly Stretch[]): Pick<MailPieces, "chunks" | "cut"> {
    const lines: Array<{ sent: SentLine; cost: number }> = [];
    let left = TRANSLATE_TEXT_LIMIT;
    let current = -1;
    for (const { parts, line } of stretches) {
      for (const part of parts) {
        const cost = part.id === undefined ? part.sent.length : part.sent.length + PIECE_COST;
        if (!part.sent) continue;
        if (cost > left) return { chunks: chunked(lines), cut: true };
        left -= cost;
        // A line too long for one request goes on in the next, as a line of its own.
        const open = lines.at(-1);
        if (line !== current || !open || open.cost + cost > CHUNK) lines.push({ sent: [], cost: 0 });
        current = line;
        const into = lines.at(-1)!;
        into.sent.push(part.id === undefined ? part.sent : [part.id, part.sent]);
        into.cost += cost;
      }
    }
    return { chunks: chunked(lines), cut: false };
  }
}

function chunked(lines: ReadonlyArray<{ sent: SentLine; cost: number }>): SentLine[][] {
  const chunks: SentLine[][] = [];
  let room = 0;
  for (const { sent, cost } of lines) {
    if (!sent.some((part) => typeof part !== "string")) continue;
    if (chunks.length === 0 || cost > room) {
      chunks.push([]);
      room = CHUNK;
    }
    chunks.at(-1)!.push(sent);
    room -= cost;
  }
  return chunks;
}

/** The links and email addresses in a text, in order, none over another. */
function standing(text: string): Array<{ start: number; end: number; sent: string }> {
  const found: Array<{ start: number; end: number; sent: string }> = [];
  for (const match of text.matchAll(LINK)) {
    let end = match.index + match[0].length;
    while (end > match.index && AFTER_LINK.has(text[end - 1]!)) end--;
    found.push({ start: match.index, end, sent: LINK_STAND_IN });
  }
  const links = found.length;
  let link = 0;
  for (const [start, end] of addressesIn(text)) {
    // One inside a link ("https://user@host") is part of it.
    while (link < links && found[link]!.end <= start) link++;
    if (link < links && found[link]!.start < end) continue;
    found.push({ start, end, sent: ADDRESS_STAND_IN });
  }
  return found.sort((a, b) => a.start - b.start);
}

/** Words as a request carries them: without what shows nothing, every run of spaces one space, none at the ends. */
function readable(text: string): string {
  return text
    // The joiners that Persian and Hindi write inside a word stay.
    .replace(INVISIBLE, (char, at: number) => ((char === "\u200c" || char === "\u200d") && LETTER.test(text[at - 1] ?? "") && LETTER.test(text[at + 1] ?? "") ? char : ""))
    .replace(/\s+/g, " ")
    .trim();
}

/** A stretch of words in parts of at most PIECE_MAX characters, and at every line break of a text that shows them. */
function cutLong(text: string, pre: boolean): string[] {
  const out: string[] = [];
  for (const line of pre ? text.split(/(\n)/) : [text]) {
    let from = 0;
    while (line.length - from > PIECE_MAX) {
      const room = line.slice(from, from + PIECE_MAX);
      const sentence = Math.max(...[". ", "! ", "? ", "。"].map((end) => room.lastIndexOf(end)));
      const word = room.lastIndexOf(" ");
      const at = sentence > PIECE_MAX / 2 ? sentence + 1 : word > 0 ? word : PIECE_MAX;
      // Never between the two halves of a character.
      const half = (line.charCodeAt(from + at) & 0xfc00) === 0xdc00 ? 1 : 0;
      out.push(line.slice(from, from + at - half));
      from += at - half;
    }
    if (from < line.length) out.push(line.slice(from));
  }
  return out;
}

/** Each stretch with its pieces in place, or null where none was given. Spaces stay where the message has them. */
function written(stretches: readonly Stretch[], pieces: ReadonlyMap<number, string>): Array<string | null> {
  // What stands before a part on its line: as the message had it, and as it is written now.
  let line = -1;
  let was = "";
  let is = "";
  return stretches.map((stretch) => {
    if (stretch.line !== line) was = is = "";
    line = stretch.line;
    // On a new line of the page nothing runs together.
    if (stretch.breaks) was = is = "";
    let changed = false;
    const out = stretch.parts.map((part) => {
      const given = part.id === undefined ? undefined : pieces.get(part.id);
      let text = part.text;
      if (given !== undefined) {
        changed = true;
        const words = part.text.trim();
        const at = part.text.indexOf(words);
        // Words may come to begin with the full stop of the sentence before, which has no space before it.
        text = (CLOSES.test(given) && !CLOSES.test(words) ? "" : part.text.slice(0, at)) + given + part.text.slice(at + words.length);
      }
      // Two words would run together where a tag stood between words of a script without spaces, or where the message has
      // a sign ("31 March. If") and the translation a word. Not inside a word, as after a letter set larger.
      const [before, after] = [last(was), first(part.text)];
      const joins = was !== "" && !/\s/.test(before) && !/\s/.test(after) && !(spaced(before) && spaced(after));
      const ends = spaced(last(is)) || ((UNSPACED.test(before) || UNSPACED.test(after)) && SPACE_AFTER.test(last(is)));
      if (joins && ends && spaced(first(text))) {
        text = ` ${text}`;
        changed = true;
      }
      if (part.text) was = part.text;
      if (text) is = text;
      return text;
    });
    return changed ? out.join("") : null;
  });
}

const first = (text: string) => String.fromCodePoint(text.codePointAt(0) ?? 0x20);
const last = (text: string) => [...text.slice(-2)].at(-1) ?? "";
/** A letter or a digit of a script that puts spaces between words. */
const spaced = (char: string) => WORD_CHAR.test(char) && !UNSPACED.test(char);

/** An answer's piece as it may be put in: one plain line, not absurdly long, or null. */
export function acceptPiece(answer: string, source: string): string | null {
  const text = answer
    // eslint-disable-next-line no-control-regex
    .replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029\s]+/g, " ")
    // What stands for a link or an address stays where the server put it, not in a piece.
    .replaceAll(LINK_STAND_IN, "").replaceAll(ADDRESS_STAND_IN, "")
    .trim();
  if (text.length > source.length * 6 + 100 || text.toLowerCase().includes(DATA_TAG)) return null;
  return text;
}
