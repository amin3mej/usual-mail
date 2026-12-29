// The words of a mail's HTML and where they stand, and the HTML written again with others in their places
// (html-words.ts), for a mail shown in another language. Made-up `.example` addresses only.
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { htmlWords, withWords } from "../../src/message/html-words.ts";
import { sanitizeHtml } from "../../src/message/sanitize.ts";

const texts = (html: string) => htmlWords(html).words.map((word) => word.text);
/** The words by the line they are on. */
const lines = (html: string) => Object.values(Object.groupBy(htmlWords(html).words, (word) => String(word.line))).map((line) => line!.map((word) => word.text));
const put = (html: string, words: string[], direction: "ltr" | "rtl" = "ltr") => withWords(htmlWords(html), new Map(words.map((word, index) => [index, word])), direction);

describe("the words of HTML", () => {
  it("one stretch between two tags, its entities read, at the place it has", () => {
    const html = "<p>Kaffee &amp; Kuchen f&uuml;r <b>zwei</b></p>";
    const { words } = htmlWords(html);
    assert.deepEqual(words.map((word) => word.text), ["Kaffee & Kuchen für ", "zwei"]);
    assert.deepEqual(words.map((word) => html.slice(word.start, word.end)), ["Kaffee &amp; Kuchen f&uuml;r ", "zwei"]);
  });

  it("words run on over a bold word or a link, and end at a paragraph, a cell and a line break", () => {
    assert.deepEqual(lines('<p>Click <a href="https://a.example"><b>here</b></a> now</p><p>Bye</p>'), [["Click ", "here", " now"], ["Bye"]]);
    assert.deepEqual(lines("<table><tr><td>One</td><td>Two</td></tr></table>Three<br>Four"), [["One"], ["Two"], ["Three"], ["Four"]]);
  });

  it("nothing of a style sheet; code is told apart, and text that shows its line breaks", () => {
    const { words } = htmlWords('<style>p > b { color: red }</style><p>Run <code>npm ci</code></p><pre>a\nb</pre><p style="color:red; white-space: pre-wrap">c\nd</p><p style="white-space: nowrap">e</p>');
    assert.deepEqual(words.map((word) => [word.text, word.code, word.pre]), [
      ["Run ", false, false], ["npm ci", true, false], ["a\nb", false, true], ["c\nd", false, true], ["e", false, false],
    ]);
  });

  it("an implied closing tag and one that closes nothing leave the rest right", () => {
    assert.deepEqual(texts("<p>One<div>Two</b></div></pre><p>Three"), ["One", "Two", "Three"]);
    assert.ok(htmlWords("<pre>a</pre>b</pre>c").words.slice(1).every((word) => !word.pre));
  });
});

describe("the HTML with other words", () => {
  it("every tag, link and picture as it was; what isn't given stays", () => {
    const html = '<p class="x">Hallo <a href="https://a.example/?a=1&amp;b=2">Welt</a><img src="cid:logo" alt="Logo" /></p><p>Ende</p>';
    assert.equal(put(html, ["Hello ", "world"]), '<p class="x">Hello <a href="https://a.example/?a=1&amp;b=2">world</a><img src="cid:logo" alt="Logo" /></p><p>Ende</p>');
  });

  it("what is put in is text, whatever it says", () => {
    const out = put("<p>Hallo</p>", ['</p><script>alert(1)</script><img src=x onerror="alert(1)"> & more']);
    assert.equal(out, "<p>&lt;/p&gt;&lt;script&gt;alert(1)&lt;/script&gt;&lt;img src=x onerror=&quot;alert(1)&quot;&gt; &amp; more</p>");
    assert.equal(sanitizeHtml(out), out.replaceAll("&quot;", '"'), "the sanitizer finds nothing to take out");
  });

  it("text runs the way the language does", () => {
    const html = '<div dir="rtl" class="m"><p style="direction: rtl; color: red">سلام</p></div>';
    assert.equal(put(html, ["Hello"]), '<div dir="ltr" class="m"><p style="direction: ltr; color: red">Hello</p></div>');
    assert.equal(put("<p>Hello</p>", ["سلام"], "rtl"), '<div dir="rtl"><p>سلام</p></div>');
    assert.equal(put('<p style="flex-direction: row">a</p>', ["b"]), '<p style="flex-direction: row">b</p>');
  });
});
