// What a model wrote as an answer, before a person sees it (docs/contract-drafting.md, "What is checked"): plain text,
// every open place a gap, nothing taken from the mails that only show how the person writes, a number that stands
// nowhere named, and nothing at all when there is no answer to show.

import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { DATA_TAG } from "../src/ai/prompt.ts";
import { ANSWER_LIMIT, checkDraft, type CheckedDraft } from "../src/drafting/check.ts";
import type { DraftQuestion } from "../src/drafting/prompt.ts";
import type { DraftSample } from "../src/drafting/samples.ts";
import { START } from "./helpers.ts";

const sample = (words: string, to = "jonas@other.example", ...names: string[]): DraftSample => ({ words, to, names });

function ask(words: string, more: Partial<DraftQuestion> = {}): DraftQuestion {
  return {
    subject: "Workshop in March",
    messages: [{ from: "Dana Whitfield", at: Date.parse(START), words, answer: true }],
    samples: [], name: "Ana Lima", points: "", nudge: false, now: Date.parse(START), timeZone: "UTC", ...more,
  };
}

const MAIL = "Hi Ana, can you run the workshop on 12 March for 1,250 euros? Details at https://lumen.example/workshop.";
const checked = (answer: string, question = ask(MAIL), more: { check?: string[]; instead?: string[] } = {}): CheckedDraft =>
  checkDraft({ answer, check: more.check ?? [], instead: more.instead ?? [] }, question)!;
const textOf = (answer: string, question?: DraftQuestion): string => checked(answer, question).text;

describe("plain text", () => {
  test("paragraphs stay; a fence, a subject line, bold and headings go, and bullets are hyphens", () => {
    assert.equal(textOf("Hi Dana,\r\n\r\n\r\n\r\nyes.  \r\n\r\nBest,\r\nAna"), "Hi Dana,\n\nyes.\n\nBest,\nAna");
    assert.equal(textOf("```text\nHi Dana,\n\nyes.\n```"), "Hi Dana,\n\nyes.");
    assert.equal(textOf("Subject: Re: Workshop in March\n\nHi Dana,\n\nyes."), "Hi Dana,\n\nyes.");
    assert.equal(textOf("Betreff: Workshop\nHallo Dana,\n\nja."), "Hallo Dana,\n\nja.");
    assert.equal(textOf("Hi Dana,\n\n## Two things\n\n* the **room**\n• the lunch"), "Hi Dana,\n\nTwo things\n\n- the room\n- the lunch");
  });

  test("line breaks written out as two characters are line breaks", () => {
    assert.equal(textOf("Hi Dana,\\n\\nyes.\\n\\nBest,\\nAna"), "Hi Dana,\n\nyes.\n\nBest,\nAna");
    assert.equal(textOf("The path is C:\\new.\n\nAna"), "The path is C:\\new.\n\nAna", "not when it has real ones");
  });

  test("control characters and marks that turn text around are taken out; a joiner of the script stays", () => {
    assert.equal(textOf("Hi\u0000 Dana,\u202e yes\u2066.\ufeff"), "Hi Dana, yes.");
    assert.equal(textOf("می\u200cخواهم"), "می\u200cخواهم");
  });

  test("a dash between two halves of a sentence becomes a comma, unless they or the conversation write so", () => {
    assert.equal(textOf("Yes — that works.\n\nMonday—Friday is fine."), "Yes, that works.\n\nMonday, Friday is fine.");
    assert.equal(textOf("Yes — that works.", ask(MAIL, { samples: [sample("Hi Jonas, all good here — see you on Monday then.")] })), "Yes — that works.");
    assert.equal(textOf("Yes — that works.", ask("Can you come — or not?")), "Yes — that works.");
  });

  test("a very long one is cut where a paragraph ends", () => {
    const paragraph = `${"word ".repeat(300).trim()}.`;
    const text = textOf(Array(10).fill(paragraph).join("\n\n"));
    assert.ok(text.length <= ANSWER_LIMIT && text.length > ANSWER_LIMIT / 2);
    assert.ok(text.endsWith("word."), "a whole paragraph");
    assert.equal(textOf("x".repeat(20_000)).length, ANSWER_LIMIT);
  });
});

describe("nothing to show", () => {
  test("no answer, another shape, or one that repeats the marks around the mail", () => {
    for (const value of [null, "Hi", {}, { answer: "Hi" }, { answer: 4, check: [], instead: [] }, { answer: "  \n ", check: [], instead: [] }]) {
      assert.equal(checkDraft(value, ask(MAIL)), null, JSON.stringify(value));
    }
    assert.equal(checkDraft({ answer: `Hi <${DATA_TAG}-1f>`, check: [], instead: [] }, ask(MAIL)), null);
  });
});

describe("gaps", () => {
  test("each open place once, in the order of the text; brackets that stand in the mail are none", () => {
    const question = ask("The files are in [Shared/2026]. When do you have time?");
    const draft = checked("The files in [Shared/2026] are fine. I have time on [day] or [another day], so [day].", question);
    assert.deepEqual(draft.gaps, ["[day]", "[another day]"]);
  });

  test("an address the server had taken out is always one, and so is an address the model wrote", () => {
    assert.deepEqual(checked("Write to [address].", ask("Write to [address].")).gaps, ["[address]"]);
    const invented = checked("Send it to ana.lima@northwind.example please.");
    assert.deepEqual([invented.text, invented.gaps, invented.taken], ["Send it to [address] please.", ["[address]"], ["address"]]);
  });
});

describe("what only the person's other mails hold", () => {
  const other = sample("Hi Jonas,\n\nthe price is €450, see www.booking.example/ana or call 030 5551234. I told Priya too.\n\nBest,\nAna", "jonas@other.example", "Jonas Berg");

  test("a link or site of theirs is a gap; one of this conversation stays, on any page", () => {
    const draft = checked("Book at https://www.booking.example/ana, or booking.example. The details are at https://lumen.example/other.", ask(MAIL, { samples: [other] }));
    assert.equal(draft.text, "Book at [link], or [link]. The details are at https://lumen.example/other.");
    assert.deepEqual(draft.taken, ["link"]);
    assert.equal(textOf("See https://made-up.example/page."), "See [link].", "a link that stands nowhere is made up");
    assert.equal(textOf("We use figma.com for that."), "We use figma.com for that.", "a site nobody named is only a word");
  });

  test("a number of theirs is a gap; small ones, this conversation's in any writing, and years near today stay", () => {
    const draft = checked("It costs €450. On 12 March at 10:30, for 1.250 euros, in 2027. Room 4.", ask(MAIL, { samples: [other] }));
    assert.equal(draft.text, "It costs €[number]. On 12 March at 10:30, for 1.250 euros, in 2027. Room 4.");
    assert.deepEqual([draft.taken, draft.gaps, draft.check], [["number"], ["[number]"], []]);
  });

  test("whom they wrote to isn't named, unless this conversation names them or it is how they sign", () => {
    const question = ask(MAIL, { samples: [other] });
    assert.equal(textOf("Hi Jonas,\n\nyes. Jonas comes too.\n\nAna", question), "Hi [name],\n\nyes. [name] comes too.\n\nAna");
    assert.equal(textOf("Jonas comes too.", ask("Is jonas coming?", { samples: [other] })), "Jonas comes too.");
    const namesake = sample("Hi Ana,\n\nthank you for the photos of the shop.\n\nAna", "ana@photo.example", "Ana Brandt");
    assert.equal(textOf("Hi Dana,\n\nyes.\n\nAna", ask("Is it free?", { name: null, samples: [namesake] })), "Hi Dana,\n\nyes.\n\nAna");
  });

  test("only the name a mail greets: a company's words and names that start a sentence are left alone", () => {
    const company = sample("Hello,\n\ncould you repair the door at the office this week?", "office@quay.example", "The Office Team");
    assert.equal(textOf("The office is free. Our Office Team will help.", ask(MAIL, { samples: [company] })), "The office is free. Our Office Team will help.");
    const will = sample("Hi Will,\n\nthe files are on the server now.", "will@other.example", "Will Turner");
    assert.equal(textOf("Hi Will,\n\nWill you be there?", ask(MAIL, { samples: [will] })), "Hi [name],\n\nWill you be there?");
  });

  test("what stands in mails to two different people is their own: a phone number, a booking page", () => {
    const again = sample("Hi Mia,\n\nbook at www.booking.example/ana or call 030 5551234.\n\nBest,\nAna", "mia@third.example", "Mia Holm");
    const answer = "Call me at 030 5551234 or book at www.booking.example/ana.";
    assert.equal(textOf(answer, ask(MAIL, { samples: [other, again] })), answer);
    const same = { ...again, to: other.to };
    assert.equal(textOf(answer, ask(MAIL, { samples: [other, same] })), "Call me at [number] or book at [link].", "two mails to one person say no more than one");
  });
});

describe("what to look at", () => {
  test("a number that stands nowhere is named, at most two; what the person typed is known", () => {
    const draft = checked("That makes 480 euros, invoice 20991 and 7% off, or $5.");
    assert.equal(draft.text, "That makes 480 euros, invoice 20991 and 7% off, or $5.");
    assert.deepEqual(draft.check, ["Check 480 euros: it isn't in this conversation.", "Check 20991: it isn't in this conversation."]);
    assert.deepEqual(checked("That makes 480 euros.", ask(MAIL, { points: "480 for the day" })).check, []);
    assert.deepEqual(checked("That is $5 more, for 12 people at 9:30.").check, ["Check $5: it isn't in this conversation."], "money however small");
    assert.deepEqual(checked("€1,250.00 is fine, and so is EUR 1.250,00.").check, [], "cents make no other amount");
  });

  test("the model's lines: at most three, once each, short, without quotes; its other answers are a few words", () => {
    const draft = checked("Yes.", undefined, {
      check: ["\"You can do 12 March.\"", "You can do 12 March.", " Attach the\ncontract. ", "x".repeat(300), "One too many."],
      instead: ["Say no.", "“Ask what it costs”", "Say no", "Suggest a different day in the last week of April", "Ask for more time", "Say yes"],
    });
    assert.equal(draft.check.length, 3);
    assert.deepEqual(draft.check.slice(0, 2), ["You can do 12 March.", "Attach the contract."]);
    assert.ok(draft.check[2]!.length <= 120);
    assert.deepEqual(draft.instead, ["Say no", "Ask what it costs", "Ask for more time"]);
  });
});
