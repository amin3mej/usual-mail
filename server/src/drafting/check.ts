// What a model wrote as an answer, before a person sees it (docs/contract-drafting.md, "What is checked"). The model is
// told all of this (prompt.ts); here the server makes sure of it as far as rules can: plain text, nothing taken from the
// mails that only show how the person writes, every open place listed, and a number that stands nowhere named. Pure.

import { ADDRESS_STAND_IN } from "@usualmail/core";
import { withoutAddresses } from "../ai/addresses.ts";
import { DATA_TAG, shortenSummary } from "../ai/prompt.ts";
import { DRAFT_SCHEMA, type DraftQuestion } from "./prompt.ts";
import type { DraftSample } from "./samples.ts";

export interface CheckedDraft {
  text: string;
  gaps: string[];
  check: string[];
  instead: string[];
  /** What was taken out, by kind and never by its words, for the log: "number", "link", "name", "address". */
  taken: string[];
}

/** The longest answer kept: a mail, not an essay. */
export const ANSWER_LIMIT = 6_000;
const GAPS_MAX = 10;
const CHECKS_MAX = 3;
/** Numbers the server itself points at, beside the model's own lines. */
const NUMBER_CHECKS_MAX = 2;
const CHECK_LIMIT = 120;
const INSTEAD_MAX = 3;
const INSTEAD_LIMIT = 40;
/** How much of a mail's first line is looked at for whom it greets. */
const GREETING_READ = 80;

/** A line break, a bidirectional override or another control character; not the joiners some scripts are written with. */
// eslint-disable-next-line no-control-regex
const CONTROL = /[\u0000-\u0009\u000b-\u001f\u007f-\u009f\u200b\u202a-\u202e\u2066-\u2069\ufeff]/g;
const SUBJECT_LINE = /^(?:subject|betreff|objet|asunto|oggetto|onderwerp|assunto)\s?:.*\n+/i;
const GAP = /\[[^\[\]\n]{1,60}\]/g;
const LINK = /\b(?:https?:\/\/|www\.)[^\s<>"'()\[\]]{1,2000}/gi;
/** A site named without a link: "northwind.example". */
const SITE = /(?<![\p{L}\p{N}@.-])(?:[a-z0-9][a-z0-9-]{0,62}\.){1,5}[a-z]{2,24}(?![\p{L}\p{N}-])/giu;
const NUMBER = /\d(?:[\d.,'’]{0,20}\d)?/g;
const BEFORE_MONEY = /(?:[€$£¥]|(?<!\p{L})(?:EUR|USD|GBP|CHF))\s?$/u;
const AFTER_MONEY = /^\s?(?:[€$£¥%]|(?:EUR|USD|GBP|CHF|euros?|dollars?)(?!\p{L}))/iu;

/** The answer as a person may see it, or null when there is none to show. */
export function checkDraft(value: unknown, question: DraftQuestion): CheckedDraft | null {
  const given = DRAFT_SCHEMA.safeParse(value);
  if (!given.success) return null;
  let text = plain(given.data.answer);
  if (!text || text.toLowerCase().includes(DATA_TAG)) return null;

  const known = [question.subject, question.points, question.name ?? "", ...question.messages.flatMap((message) => [message.from, message.words])].join("\n");
  const { samples } = question;
  const taken = new Set<string>();
  // "One — two" reads like a machine unless they write so themselves.
  if (!known.includes("—") && !samples.some((sample) => sample.words.includes("—"))) text = text.replace(/(\p{L}) ?— ?(?=\p{L})/gu, "$1, ");
  // The model is given no address, so one it writes is made up.
  const withAddresses = text;
  text = withoutAddresses(text);
  if (text !== withAddresses) taken.add("address");
  text = withoutLinks(text, known, samples, taken);
  text = withoutNames(text, known, samples, taken);
  const numbers = withoutNumbers(text, known, samples, question.now, taken);
  text = numbers.text;

  const gaps = [...new Set(text.match(GAP) ?? [])].filter((gap) => gap === ADDRESS_STAND_IN || !known.includes(gap)).slice(0, GAPS_MAX);
  const strange = numbers.strange.slice(0, NUMBER_CHECKS_MAX).map((number) => `Check ${number}: it isn't in this conversation.`);
  return {
    text,
    gaps,
    check: [...once(given.data.check.map((each) => shortenSummary(line(each), CHECK_LIMIT)), CHECKS_MAX), ...strange],
    // A chip is a few words, or it isn't one.
    instead: once(given.data.instead.map((each) => line(each).replace(/\.$/, "")).filter((each) => each.length <= INSTEAD_LIMIT), INSTEAD_MAX),
    taken: [...taken],
  };
}

/** The lines that say something, each once, at most `most`. */
function once(list: readonly string[], most: number): string[] {
  const kept = list.filter((each) => each && !each.toLowerCase().includes(DATA_TAG));
  return kept.filter((each, i) => kept.findIndex((other) => other.toLowerCase() === each.toLowerCase()) === i).slice(0, most);
}

/** Plain text with empty lines between paragraphs: no fence, no subject line, no bold or heading marks. */
function plain(answer: string): string {
  let text = answer.replace(/\r\n?|[\u000b\u000c\u0085\u2028\u2029]/g, "\n").replace(/\t/g, " ").replace(CONTROL, "").trim();
  // Line breaks written out: the whole answer is one line that holds "\n" as two characters.
  if (!text.includes("\n") && text.includes("\\n")) text = text.replaceAll("\\n", "\n");
  text = text.replace(/^```[a-z]{0,20}\n/i, "").replace(/\n```$/, "").trim().replace(SUBJECT_LINE, "");
  text = text.split("\n").map((each) => each.trimEnd().replace(/^#{1,6} /, "").replace(/^[*•] /, "- ")).join("\n");
  text = text.replace(/\*\*([^*\n]{1,400})\*\*/g, "$1").replace(/\n{3,}/g, "\n\n").trim();
  if (text.length <= ANSWER_LIMIT) return text;
  const end = text.lastIndexOf("\n\n", ANSWER_LIMIT);
  return text.slice(0, end > 0 ? end : ANSWER_LIMIT).trimEnd();
}

/** One line of a list as an app shows it: without quotes around it. */
function line(text: string): string {
  return text.replace(/\s+/g, " ").replace(CONTROL, "").trim().replace(/^["'“‘«]+|["'”’»]+$/g, "").trim();
}

/** The person's own, when it stands in mails to two different people: their phone number, their booking page. */
function theirOwn(samples: readonly DraftSample[], holds: (words: string) => boolean): boolean {
  return new Set(samples.filter((sample) => holds(sample.words)).map((sample) => sample.to)).size >= 2;
}

/** A link the conversation doesn't hold, or a site only the sample mails name, is a gap. */
function withoutLinks(text: string, known: string, samples: readonly DraftSample[], taken: Set<string>): string {
  const lower = known.toLowerCase();
  const read = samples.map((sample) => sample.words.toLowerCase());
  const allowed = (site: string) => lower.includes(site) || theirOwn(samples, (words) => words.toLowerCase().includes(site));
  const out = text.replace(LINK, (found) => {
    // The mark that ends the sentence isn't the link's.
    const end = /[.,;:!?]{0,3}$/.exec(found)![0];
    const site = found.slice(0, found.length - end.length).toLowerCase().replace(/^https?:\/\//, "").replace(/^www\./, "").split(/[/?#:]/)[0]!;
    if (allowed(site)) return found;
    taken.add("link");
    return `[link]${end}`;
  });
  return out.replace(SITE, (site) => {
    if (allowed(site.toLowerCase()) || !read.some((words) => words.includes(site.toLowerCase()))) return site;
    taken.add("link");
    return "[link]";
  });
}

/** A name that is also how a sentence starts: only one in a greeting is taken for the name. */
const ALSO_WORDS = new Set(["Will", "May", "Hope"]);
const whole = (name: string, flags: string) => new RegExp(`(?<![\\p{L}\\p{N}])${name}(?![\\p{L}\\p{N}])`, flags);

/**
 * Whoever a sample mail greets isn't named to somebody else, unless this conversation names them too. Only the words of a
 * greeting that are in its receiver's name count: the rest of a name ("Quay Properties") may be a word like any other.
 */
function withoutNames(text: string, known: string, samples: readonly DraftSample[], taken: Set<string>): string {
  const names = new Set<string>();
  for (const sample of samples) {
    const greeting = sample.words.split(/[,!\n]/, 1)[0]!.slice(0, GREETING_READ);
    for (const part of sample.names.flatMap((name) => name.split(/[\s,]+/))) {
      if (/^\p{Lu}[\p{L}'’-]{2,40}$/u.test(part) && whole(part, "u").test(greeting)) names.add(part);
    }
  }
  let out = text;
  for (const name of names) {
    if (whole(name, "iu").test(known)) continue;
    const said = out;
    out = said.replace(whole(name, "gu"), (found, at: number) => {
      const after = at + found.length;
      // How they sign may be the name of somebody they wrote to ("Ana" to another Ana): it stands at the very end.
      if (after === said.length || (ALSO_WORDS.has(name) && said[after] !== ",")) return found;
      taken.add("name");
      return "[name]";
    });
  }
  return out;
}

/** The digits of a number, without separators or cents: "1.250,00" and "1,250" are both "1250". */
function digits(number: string): string {
  return number.replace(/[.,]\d{1,2}$/, "").replace(/\D/g, "");
}

/**
 * A number of three digits or more, or an amount of money, that only the sample mails hold is a gap; one that stands
 * nowhere is named, for the person to look at. Days, times and other small numbers are left alone.
 */
function withoutNumbers(text: string, known: string, samples: readonly DraftSample[], now: number, taken: Set<string>): { text: string; strange: string[] } {
  const year = new Date(now).getUTCFullYear();
  const found = new Set((known.match(NUMBER) ?? []).map(digits));
  for (const near of [year - 1, year, year + 1]) found.add(String(near));
  const strange = new Set<string>();
  const out = text.replace(NUMBER, (number, at: number) => {
    const key = digits(number);
    const before = BEFORE_MONEY.exec(text.slice(Math.max(0, at - 5), at))?.[0] ?? "";
    const after = AFTER_MONEY.exec(text.slice(at + number.length, at + number.length + 9))?.[0] ?? "";
    if ((key.length < 3 && !before && !after) || found.has(key)) return number;
    const holds = (words: string) => (words.match(NUMBER) ?? []).some((other) => digits(other) === key);
    if (theirOwn(samples, holds)) return number;
    if (samples.some((sample) => holds(sample.words))) {
      taken.add("number");
      return "[number]";
    }
    strange.add(`${before}${number}${after}`);
    return number;
  });
  // The groups of one phone number are one gap.
  return { text: out.replace(/\[number\](?:[ /.-]\[number\])+/g, "[number]"), strange: [...strange] };
}
