// When a mail has gone unanswered long enough (docs/contract-answers.md, "What owes an answer"): working time, Monday to
// Friday, in the server's own time zone. Pure.

import { ANSWER_DUE_WORKING_DAYS, ANSWER_KEPT_DAYS, type AnswerOwedBy } from "@usualmail/core";

const DAY_MS = 24 * 60 * 60_000;

const clocks = new Map<string, Intl.DateTimeFormat>();

/** The date and time a clock in `timeZone` shows at `at`, read as if it were UTC, in whole seconds. */
function wallClock(at: number, timeZone: string): number {
  let clock = clocks.get(timeZone);
  if (!clock) {
    clock = new Intl.DateTimeFormat("en-US", {
      timeZone, year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric", second: "numeric", hourCycle: "h23",
    });
    clocks.set(timeZone, clock);
  }
  const part = new Map(clock.formatToParts(new Date(at)).map(({ type, value }) => [type, Number(value)]));
  return Date.UTC(part.get("year")!, part.get("month")! - 1, part.get("day")!, part.get("hour")!, part.get("minute")!, part.get("second")!);
}

/** When the next day starts in `timeZone`. */
function nextMidnight(at: number, timeZone: string): number {
  const wall = wallClock(at, timeZone);
  const target = wall - (wall % DAY_MS) + DAY_MS;
  // As far ahead as the clock says, then once more: the clocks may change on the way. Where midnight itself is skipped,
  // the day starts at the first guess, an hour in.
  const guess = Math.floor(at / 1000) * 1000 + (target - wall);
  const corrected = guess + (target - wallClock(guess, timeZone));
  return wallClock(corrected, timeZone) >= target ? corrected : guess;
}

/** `at` moved by whole working days: time on a Saturday or a Sunday doesn't count. */
export function addWorkingDays(at: number, days: number, timeZone: string): number {
  let left = days * DAY_MS;
  let from = at;
  for (;;) {
    const midnight = nextMidnight(from, timeZone);
    const weekday = new Date(wallClock(from, timeZone)).getUTCDay();
    if (weekday !== 0 && weekday !== 6) {
      if (left <= midnight - from) return from + left;
      left -= midnight - from;
    }
    from = midnight;
  }
}

/** When a mail sent at `at` is listed, if nobody has answered it by then. */
export function answerDueAt(owedBy: AnswerOwedBy, at: number, timeZone: string): number {
  return addWorkingDays(at, ANSWER_DUE_WORKING_DAYS[owedBy], timeZone);
}

/** When it leaves the lists by itself. */
export function answerGoneAt(at: number): number {
  return at + ANSWER_KEPT_DAYS * DAY_MS;
}

/** Mail sent before this has left them already. */
export function answersSince(now: number): number {
  return now - ANSWER_KEPT_DAYS * DAY_MS;
}
