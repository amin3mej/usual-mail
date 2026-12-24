/**
 * A rule and the mail an inbox already holds (docs/contract-rules.md; the owner's order of 2026-12-23): how much of it a
 * match fits, seen before the rule is made, and sorting that mail by the rule too. Person only. Rules themselves are in
 * `domain.ts`.
 */
import type { Id, Rule, RuleMatch, Thread } from "./domain.ts";

export interface RuleMatchesInput {
  inboxId: Id;
  match: RuleMatch;
}

/** How many threads `RuleMatches.newest` holds at most. */
export const RULE_MATCHES_NEWEST = 3;

export interface RuleMatches {
  /** The threads that are the match's mail: every incoming message fits it, and the inbox wrote in none of them. */
  threads: number;
  /** The newest of them, newest first, at most `RULE_MATCHES_NEWEST`. */
  newest: Thread[];
  /** The match's `domain` is one where anybody can have an address, such as gmail.com: its mail isn't one company's. */
  anyone?: boolean;
}

/** Which stored mail a rule sorts. At least one of the two is needed. */
export interface ApplyRuleInput {
  /**
   * The mail the person was looking at: sorted whatever they did with it by hand, as long as its first incoming message
   * fits the rule. At most 200.
   */
  threadIds?: Id[];
  /** Every thread that is the rule's mail, except where a person sorted it by hand. */
  all?: boolean;
}

/** What `applyRule` did. The threads and their records come as events, not here: there may be thousands. */
export interface ApplyRuleResult {
  /** The records' `batch`, for undoing them together. Absent when nothing changed. */
  batch?: Id;
  /** How many threads changed. */
  changed: number;
  /** The rule as it is now: its `hits` count them. */
  rule: Rule;
}
