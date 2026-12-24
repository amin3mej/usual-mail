/**
 * `$search` over messages, as far as Microsoft documents it: KQL with words, "phrases", AND, NOT, and `property:value`
 * for the properties in its table; words are looked for in from, subject and body; at most 1,000 results, newest sent
 * first. Two restrictions on one property with only a space between them mean either, as KQL's reference has it
 * (Exchange's page says both).
 */
import type { Email } from "postal-mime";
import { hasFiles, QueryError, textOf } from "./resource.ts";
import type { FakeMessage } from "./store.ts";

const MOST = 1000;

export function searchMessages(messages: readonly FakeMessage[], written: string): FakeMessage[] {
  const query = /^"(.*)"$/s.exec(written.trim())?.[1];
  if (query === undefined) throw new QueryError(400, "ErrorInvalidUrlQuery");
  const tests = termsOf(query.replace(/\\(["\\])/g, "$1"));
  return messages.filter((message) => !message.isDraft || message.sent > 0)
    .filter((message) => tests.every((test) => test(message)))
    .sort((a, b) => b.sent - a.sent || b.order - a.order)
    .slice(0, MOST);
}

type Test = (message: FakeMessage) => boolean;

/** Every one of them holds. */
function termsOf(query: string): Test[] {
  const tests: Test[] = [];
  const pattern = /\s*(?:(AND|OR|NOT)(?=\s)|(-)?(?:(\w+)(:|>=|<=|>|<|=))?(?:"([^"]*)"|([^\s"]+)))/gy;
  let operator: string | undefined;
  let before: string | undefined;
  for (let at = 0; at < query.trimEnd().length; at = pattern.lastIndex) {
    pattern.lastIndex = at;
    const found = pattern.exec(query);
    if (!found || found[1] === "OR" || (found[1] && operator)) throw new QueryError(400, "SearchQueryNotValid");
    if (found[1]) {
      operator = found[1];
      continue;
    }
    const property = found[3]?.toLowerCase();
    const test = termOf(property, found[4] ?? ":", found[5] ?? found[6] ?? "", found[5] !== undefined);
    const last = tests.at(-1);
    if (operator === "NOT" || found[2]) tests.push((message) => !test(message));
    else if (last && !operator && property !== undefined && property === before) tests[tests.length - 1] = (message) => last(message) || test(message);
    else tests.push(test);
    before = property;
    operator = undefined;
  }
  if (!tests.length || operator) throw new QueryError(400, "SearchQueryNotValid");
  return tests;
}

function termOf(property: string | undefined, operator: string, value: string, phrase: boolean): Test {
  switch (property) {
    case undefined:
      return (message) => holds(`${people(message.email.from)} ${message.email.subject ?? ""} ${textOf(message)}`, value, phrase);
    case "from":
      return (message) => holds(people(message.email.from), value, phrase);
    case "to":
      return (message) => holds(people(...(message.email.to ?? [])), value, phrase);
    case "recipients":
      return (message) => holds(people(...(message.email.to ?? []), ...(message.email.cc ?? []), ...(message.email.bcc ?? [])), value, phrase);
    case "subject":
      return (message) => holds(message.email.subject ?? "", value, phrase);
    case "hasattachments":
    case "hasattachment":
      return (message) => hasFiles(message) === (value === "true");
    case "received": {
      if (!/^\d{4}-\d\d-\d\d$/.test(value)) throw new QueryError(400, "SearchQueryNotValid");
      return (message) => compareDay(new Date(message.received).toISOString().slice(0, 10), operator, value);
    }
    default:
      throw new QueryError(400, "SearchQueryNotValid");
  }
}

function people(...list: Array<Email["from"]>): string {
  return list.map((entry) => `${entry?.name ?? ""} ${entry?.address ?? ""}`).join(" ");
}

function compareDay(day: string, operator: string, value: string): boolean {
  switch (operator) {
    case ">=": return day >= value;
    case "<=": return day <= value;
    case ">": return day > value;
    case "<": return day < value;
    default: return day === value;
  }
}

/** Words match whole words or their beginnings with "*"; an address matches as it is written. */
function holds(text: string, value: string, phrase: boolean): boolean {
  const words = (from: string) => from.toLowerCase().split(/[^\p{L}\p{N}]+/u).filter(Boolean);
  const wanted = words(value);
  if (!wanted.length) return false;
  const there = words(text);
  const starts = !phrase && value.endsWith("*");
  return there.some((_, from) => wanted.every((word, index) => {
    const found = there[from + index];
    return starts && index === wanted.length - 1 ? found?.startsWith(word) : found === word;
  }));
}
