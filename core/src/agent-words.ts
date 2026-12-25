/**
 * What an agent may do and what it did, in the words the dashboard and the command line show (docs/contract-agents.md).
 * The apps say the log in the same words: `fixtures/agent-log.json` holds both to them.
 */
import type { AgentLevel, AgentLogEntry } from "./agents.ts";

/** The levels, as a person chooses them, each with what it lets an agent do. */
export const AGENT_LEVEL_WORDS: Record<AgentLevel, { name: string; explain: string }> = {
  read: { name: "Read", explain: "List, search and open the inbox's mail and files." },
  draft: { name: "Read and draft", explain: "Also leave drafts there for you. Only you can send them." },
  act: { name: "Read, draft and act", explain: "Also sort mail, mark it done and suggest rules, as far as the inbox's trust lets it." },
};

/** The lists an entry can name, as the apps name them. */
const LISTS: Record<string, string> = {
  home: "Home",
  waiting: "Snoozed",
  screening: "Screening",
  tasks: "Tasks",
  answers: "To reply",
  handled: "Handled",
  triage: "mail to sort",
  drafts: "Drafts",
  "category:conversation": "conversations",
  "category:newsletter": "newsletters",
  "category:invoice": "invoices",
  "category:receipt": "receipts",
  "category:notification": "updates",
  "category:otp": "one-time codes",
  "category:unknown": "mail not sorted yet",
  "stack:reply_later": "Reply later",
  "stack:set_aside": "Pinned",
};

type Deed = [did: (it: string) => string, wants: (it: string) => string];

/** An action done, and proposed, about `it`: a mail's subject in quotes, or how many mails. */
const DEEDS: Record<string, Deed> = {
  decide: [(it) => `Sorted ${it}`, (it) => `sort ${it}`],
  done: [(it) => `Marked ${it} done`, (it) => `mark ${it} done`],
  not_done: [(it) => `Marked ${it} not done`, (it) => `mark ${it} not done`],
  read: [(it) => `Marked ${it} read`, (it) => `mark ${it} read`],
  unread: [(it) => `Marked ${it} unread`, (it) => `mark ${it} unread`],
  "stack:reply_later": [(it) => `Put ${it} in Reply later`, (it) => `put ${it} in Reply later`],
  "stack:set_aside": [(it) => `Pinned ${it}`, (it) => `pin ${it}`],
  unstack: [(it) => `Took ${it} out of Reply later or Pinned`, (it) => `take ${it} out of Reply later or Pinned`],
  come_back: [(it) => `Snoozed ${it}`, (it) => `snooze ${it}`],
  cancel_come_back: [(it) => `Ended the snooze of ${it}`, (it) => `end the snooze of ${it}`],
  allow_sender: [(it) => `Let the sender of ${it} in`, (it) => `let the sender of ${it} in`],
  block_sender: [(it) => `Blocked the sender of ${it}`, (it) => `block the sender of ${it}`],
  trash: [(it) => `Moved ${it} to the trash`, (it) => `move ${it} to the trash`],
  task: [(it) => `Added ${it} to Tasks`, (it) => `add ${it} to Tasks`],
  not_task: [(it) => `Took ${it} off Tasks`, (it) => `take ${it} off Tasks`],
  no_answer: [(it) => `Marked ${it} as needing no reply`, (it) => `mark ${it} as needing no reply`],
};

/** An action by its words (`AgentLogDeed`); one that isn't known here only says that something was changed. */
function deed(words: string): Deed {
  const list = words.startsWith("categorize:") ? LISTS[words.replace("categorize", "category")] : undefined;
  if (list) return [(it) => `Put ${it} in ${list}`, (it) => `put ${it} in ${list}`];
  return DEEDS[words] ?? [(it) => `Changed ${it}`, (it) => `change ${it}`];
}

/** What an entry says, but for its inbox and its time: "Opened “Quarterly plan”", "Searched for “invoice”: 3 mails". */
export function agentLogWords(entry: AgentLogEntry): string {
  const { kind, count, words = "" } = entry;
  const times = count > 1 ? `, ${count} times` : "";
  switch (kind) {
    case "listed":
      return words === "brief" ? "Read a brief" : `Looked at ${listName(words)}: ${amount(count, words)}`;
    case "searched":
      return `${words ? `Searched for ${quoted(words)}` : "Searched"}: ${count === 0 ? "nothing found" : amount(count)}`;
    case "opened":
      return `Opened ${subject(entry)}${times}`;
    case "file":
      return `Opened ${words ? `the file ${quoted(words)}` : "a file"}${times}`;
    case "followed":
      return "Listened for new mail and changes";
    case "drafted":
      return words ? `Wrote a draft, ${quoted(words)}` : "Wrote a draft";
    case "undrafted":
      return words ? `Deleted a draft, ${quoted(words)}` : "Deleted a draft";
    case "acted":
      return deed(words)[0](mails(entry));
    case "proposed":
      return `Asked to ${deed(words)[1](mails(entry))}`;
    case "undid":
      return entry.threadId ? `Undid a change to ${subject(entry)}` : `Undid ${count === 1 ? "a change" : `${count} changes`}`;
    case "rule":
      return `Changed the rules: ${quoted(words)}`;
    case "guide":
      return "Changed the guide";
    case "brief":
      return "Wrote a brief";
    // From a server newer than whoever shows it.
    default:
      return "Did something this version can't name";
  }
}

/** A list's name; several categories in one by all of theirs, and one that isn't known here as "a list". */
function listName(list: string): string {
  const categories = /^category:(.+)$/.exec(list)?.[1]?.split(",").map((category) => LISTS[`category:${category}`]);
  if (categories && categories.length > 1 && categories.every((name) => name !== undefined)) return categories.join(" and ");
  return LISTS[list] ?? "a list";
}

function amount(count: number, list = ""): string {
  const [one, many] = list === "drafts" ? ["draft", "drafts"] : list === "handled" ? ["change", "changes"] : ["mail", "mails"];
  return count === 0 ? "nothing there" : `${count} ${count === 1 ? one : many}`;
}

/** The mail an entry is about, or how many. */
const mails = (entry: AgentLogEntry): string => (entry.threadId ? subject(entry) : `${entry.count} ${entry.count === 1 ? "mail" : "mails"}`);

function subject(entry: AgentLogEntry): string {
  if (entry.subject === undefined) return "a mail that is gone";
  return entry.subject.trim() ? quoted(entry.subject) : "a mail without a subject";
}

const quoted = (text: string): string => `“${text}”`;
