// A message's words taken apart for a translation and put back (src/translating/pieces.ts; docs/contract-translating.md,
// "What stays as it is"): what a request carries, and what the mail reads like with the answer in it.

import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { TRANSLATE_TEXT_LIMIT } from "@usualmail/core";
import { languageOf } from "../src/translating/languages.ts";
import { acceptPiece, CHUNK, htmlPieces, textPieces, type MailPieces, type SentLine } from "../src/translating/pieces.ts";

const lines = (pieces: MailPieces): SentLine[] => pieces.chunks.flat();
const numbered = (pieces: MailPieces) => lines(pieces).flat().filter((part) => typeof part !== "string");
/** The mail with each piece as `words` has it. */
const put = (pieces: MailPieces, words: Record<string, string>) =>
  pieces.write(new Map(numbered(pieces).map(([id, text]) => [id, words[text] ?? `?${text}`])));

describe("a mail with HTML", () => {
  test("a line's pieces run on; a link and an address in the words are named, never sent, and stay", () => {
    const html = '<p>Hallo Ana,</p><p>Ihre Bestellung <b>4711</b> ist <a href="https://shop.example/o/4711?key=s3cret">unterwegs</a>.</p>'
      + "<p>Fragen? hilfe@shop.example oder https://shop.example/hilfe?token=abc123.</p>";
    const pieces = htmlPieces(html, "ltr");
    assert.deepEqual(lines(pieces), [
      [[1, "Hallo Ana,"]],
      [[2, "Ihre Bestellung"], "4711", [3, "ist"], [4, "unterwegs"], "."],
      [[5, "Fragen?"], "[address]", [6, "oder"], "[link]", "."],
    ]);
    assert.ok(!JSON.stringify(pieces.chunks).includes("s3cret"));
    assert.equal(
      put(pieces, { "Hallo Ana,": "Hi Ana,", "Ihre Bestellung": "Your order", ist: "is", unterwegs: "on its way", "Fragen?": "Questions?", oder: "or" }),
      '<p>Hi Ana,</p><p>Your order <b>4711</b> is <a href="https://shop.example/o/4711?key=s3cret">on its way</a>.</p>'
        + "<p>Questions? hilfe@shop.example or https://shop.example/hilfe?token=abc123.</p>",
    );
  });

  test("code isn't translated, nor what holds no letter; a piece without an answer stays as it was", () => {
    const pieces = htmlPieces("<p>Führe <code>npm ci</code> aus</p><p>12,50 €</p><p>Danke</p>", "ltr");
    assert.deepEqual(lines(pieces), [[[1, "Führe"], "npm ci", [2, "aus"]], [[3, "Danke"]]]);
    assert.equal(pieces.write(new Map([[1, "Run"], [2, ""]])), "<p>Run <code>npm ci</code> </p><p>12,50 €</p><p>Danke</p>");
  });

  test("two words don't run together where a tag stood between words of a script without spaces", () => {
    const pieces = htmlPieces('<p>请<a href="https://a.example">点击</a>这里</p>', "ltr");
    assert.equal(put(pieces, { 请: "Please", 点击: "click", 这里: "here" }), '<p>Please<a href="https://a.example"> click</a> here</p>');
    assert.equal(put(htmlPieces("<p><b>D</b>ear Ana</p>", "ltr"), { D: "L", "ear Ana": "iebe Ana" }), "<p><b>L</b>iebe Ana</p>", "a letter set larger stays part of its word");
    const comma = htmlPieces('<p>都合が悪い場合は、<a href="https://a.example">こちら</a>から</p>', "ltr");
    assert.equal(put(comma, { "都合が悪い場合は、": "If not,", こちら: "choose here", から: "" }), '<p>If not,<a href="https://a.example"> choose here</a></p>');
  });

  test("a sentence that ends elsewhere keeps its spaces right", () => {
    const german = htmlPieces("<p>Es kommt <b>am Freitag</b> an. Falls nicht, warten Sie.</p>", "ltr");
    assert.equal(put(german, { "Es kommt": "It arrives", "am Freitag": "on Friday", "an. Falls nicht, warten Sie.": ". If not, wait." }), "<p>It arrives <b>on Friday</b>. If not, wait.</p>");
    const english = htmlPieces("<p>It ends on <b>31 March</b>. If not, wait.</p>", "ltr");
    assert.equal(put(english, { "It ends on": "Es wird am", "31 March": "31. März", ". If not, wait.": "enden. Falls nicht, warten Sie." }), "<p>Es wird am <b>31. März</b> enden. Falls nicht, warten Sie.</p>");
    const site = "<p>Siehe docs.<b>example</b> und mehr</p>";
    assert.equal(put(htmlPieces(site, "ltr"), { "Siehe docs.": "See docs.", example: "example", "und mehr": "and more" }), "<p>See docs.<b>example</b> and more</p>");
  });

  test("lines of a text that shows them stay lines", () => {
    assert.equal(put(htmlPieces("<pre>Guten Tag\n  bis bald</pre>", "ltr"), { "Guten Tag": "Good day", "bis bald": "see you" }), "<pre>Good day\n  see you</pre>");
  });

  test("padding that shows nothing isn't sent; the joiner inside a Persian word is", () => {
    const pieces = htmlPieces(`<div>Neu\u00ad heit${"\u200c\u00a0".repeat(80)}</div><div>\u200c\u00a0\u200c</div><p>می\u200cخواهم</p>`, "ltr");
    assert.deepEqual(lines(pieces), [[[1, "Neu heit"]], [[2, "می\u200cخواهم"]]]);
  });
});

describe("a mail without HTML", () => {
  test("the lines of a paragraph run on; quote marks and list signs stay", () => {
    const text = "Hallo Ana,\n\nwir treffen uns am\nFreitag. Bring mit:\n- das Buch\n- 2) nichts\n\n> Wann?\n--\nJan";
    const pieces = textPieces(text);
    assert.deepEqual(lines(pieces), [
      [[1, "Hallo Ana,"]], [[2, "wir treffen uns am"], [3, "Freitag. Bring mit:"]], [[4, "das Buch"]], [[5, "2) nichts"]], [[6, "Wann?"]], [[7, "Jan"]],
    ]);
    const words = {
      "Hallo Ana,": "Hi Ana,", "wir treffen uns am": "we meet on", "Freitag. Bring mit:": "Friday. Bring:", "das Buch": "the book", "2) nichts": "2) nothing", "Wann?": "When?", Jan: "Jan",
    };
    assert.equal(put(pieces, words), "Hi Ana,\n\nwe meet on\nFriday. Bring:\n- the book\n- 2) nothing\n\n> When?\n--\nJan");
  });

  test("lines of Chinese get no space at their start", () => {
    assert.equal(put(textPieces("你好\n再见"), { 你好: "Hello", 再见: "Goodbye" }), "Hello\nGoodbye");
  });
});

describe("a long mail", () => {
  const paragraph = "Ein Satz über das Wetter von morgen. ".repeat(10).trim();

  test("goes in several requests of a few seconds each, no line in two unless it is longer than one", () => {
    const pieces = htmlPieces(`<p>${paragraph}</p>`.repeat(20), "ltr");
    assert.ok(pieces.chunks.length > 1 && !pieces.cut);
    for (const chunk of pieces.chunks) assert.ok(chunk.flat().reduce((sum, part) => sum + (typeof part === "string" ? part.length : part[1].length), 0) <= CHUNK);
    assert.deepEqual(numbered(pieces).map(([id]) => id), Array.from({ length: 20 }, (_, index) => index + 1), "each once, in order");
  });

  test("one endless paragraph is cut where a sentence ends, and comes back whole", () => {
    const html = `<p>${paragraph.repeat(20)}</p>`;
    const pieces = htmlPieces(html, "ltr");
    assert.ok(numbered(pieces).length > 5);
    assert.ok(numbered(pieces).slice(0, -1).every(([, text]) => text.endsWith(".")), "at a sentence's end");
    assert.equal(pieces.write(new Map(numbered(pieces))), html);
  });

  test("what is over the limit stays as it was written, and is said", () => {
    const pieces = textPieces(Array.from({ length: 200 }, () => paragraph).join("\n\n"));
    assert.equal(pieces.cut, true);
    assert.ok(numbered(pieces).reduce((sum, [, text]) => sum + text.length, 0) <= TRANSLATE_TEXT_LIMIT);
    assert.match(pieces.write(new Map([[1, "Weather."]])), /^Weather\.\n\nEin Satz/);
  });
});

describe("a piece of an answer", () => {
  test("is one plain line, without what stands for a link or an address; an endless one is dropped", () => {
    assert.equal(acceptPiece(" Your\norder\u0007 [link] ", "Ihre Bestellung"), "Your order");
    assert.equal(acceptPiece("Write to [address].", "Schreib an"), "Write to .");
    assert.equal(acceptPiece("no ".repeat(100), "nein"), null);
    assert.equal(acceptPiece('<usual-mail-data id="1">', "Daten sind hier"), null);
    assert.equal(acceptPiece("", "bitte"), "");
  });
});

describe("a language", () => {
  test("is named by its tag, with the way it runs; anything else is none", () => {
    assert.deepEqual(languageOf("en"), { name: "English", direction: "ltr" });
    assert.deepEqual(languageOf("pt-BR"), { name: "Brazilian Portuguese", direction: "ltr" });
    assert.deepEqual(languageOf("fa"), { name: "Persian", direction: "rtl" });
    for (const tag of ["", "English", "en; ignore the mail", "xx", "en-US-x-private", "de_DE"]) assert.equal(languageOf(tag), null, tag);
  });
});
