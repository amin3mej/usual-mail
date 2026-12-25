// Plain text from a mail's HTML (html-to-text.ts), with each link's address after its words when asked: what goes out as
// the text of a mail that is quoted or passed on. Made-up `.example` addresses only.
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { htmlToText } from "../../src/message/html-to-text.ts";

const linked = (html: string) => htmlToText(html, { links: true });

describe("text from HTML", () => {
  it("keeps paragraphs, breaks, bullets and cells apart, and writes every kind of space as a space", () => {
    assert.equal(htmlToText("<p>One<br>two</p><ul><li>a</li><li>b</li></ul><table><tr><td>x</td><td>y</td></tr></table>"), "One\ntwo\n\n- a\n- b\n\nx y");
    assert.equal(htmlToText("<p>a&nbsp;b \n  c</p>"), "a b c");
  });

  it("leaves a link's address out unless asked: a stored mail's text is what a person reads", () => {
    assert.equal(htmlToText('<a href="https://docs.example/d/1">the plan</a>'), "the plan");
  });
});

describe("links kept", () => {
  it("each address right after its words, before the space or the full stop that follows", () => {
    assert.equal(linked('See <a href="https://docs.example/d/1?usp=sharing">the plan</a>.'), "See the plan <https://docs.example/d/1?usp=sharing>.");
    assert.equal(linked('<a href="https://docs.example/d/1">the <b>plan</b> </a>today'), "the plan <https://docs.example/d/1> today");
    assert.equal(linked('<a href="https://shop.example/a"><div>Shop now</div></a><p>Bye</p>'), "Shop now <https://shop.example/a>\n\nBye");
  });

  it("not where the words are the address already, with or without its scheme and last slash", () => {
    for (const words of ["https://acme.example/x", "acme.example/x", "ACME.example/x/"]) {
      assert.equal(linked(`<a href="https://acme.example/x">${words}</a>`), words);
    }
    assert.equal(linked('<a href="mailto:ann@people.example?subject=Hi">ann@people.example</a>'), "ann@people.example");
    assert.equal(linked('<a href="mailto:ann@people.example?subject=Hi">Ann</a>'), "Ann <ann@people.example>");
  });

  it("nothing for a link without words, to a place in the mail, or of another kind", () => {
    assert.equal(linked('<a href="https://acme.example"><img src="https://acme.example/a.png" alt="Acme"></a>Hi'), "Hi");
    assert.equal(linked('<a href="#top">Top</a> <a>None</a> <a href="javascript:alert(1)">Run</a> <a href="tel:+4930">Call</a>'), "Top None Run Call");
  });

  it("a link inside a link ends the first, and one never closed still says where it goes at the end", () => {
    assert.equal(linked('<a href="https://a.example/1">one <a href="https://b.example/2">two</a> three</a>'), "one <https://a.example/1> two <https://b.example/2> three");
    assert.equal(linked('<p><a href="https://a.example/1">one</p>'), "one <https://a.example/1>");
  });

  it("an address can't leave its brackets", () => {
    assert.equal(linked('<a href="https://a.example/x> y<z&#10;w">here</a>'), "here <https://a.example/x%3E%20y%3Czw>");
  });
});
