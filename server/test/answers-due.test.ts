// When a mail has gone unanswered long enough (docs/contract-answers.md, "What owes an answer"): working time, Monday to
// Friday, in the server's own time zone, over weekends and the days the clocks change.

import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { ANSWER_DUE_WORKING_DAYS, ANSWER_KEPT_DAYS } from "@usualmail/core";
import { addWorkingDays, answerDueAt, answerGoneAt, answersSince } from "../src/answers/due.ts";

const DAY = 24 * 60 * 60_000;
const at = (iso: string): number => Date.parse(iso);
const moved = (iso: string, days: number, timeZone = "UTC"): string => new Date(addWorkingDays(at(iso), days, timeZone)).toISOString();

describe("Working days", () => {
  test("within the week, a day is a day", () => {
    assert.equal(moved("2026-11-16T09:30:00Z", 1), "2026-11-17T09:30:00.000Z"); // Monday
    assert.equal(moved("2026-11-16T09:30:00Z", 3), "2026-11-19T09:30:00.000Z");
    assert.equal(moved("2026-11-19T18:00:00Z", 1), "2026-11-20T18:00:00.000Z"); // Thursday
  });

  test("the weekend doesn't count", () => {
    assert.equal(moved("2026-11-20T10:00:00Z", 1), "2026-11-23T10:00:00.000Z"); // Friday to Monday
    assert.equal(moved("2026-11-20T10:00:00Z", 3), "2026-11-25T10:00:00.000Z");
    assert.equal(moved("2026-11-18T16:45:00Z", 3), "2026-11-23T16:45:00.000Z"); // Wednesday to Monday
  });

  test("mail sent on a weekend starts to wait on Monday", () => {
    assert.equal(moved("2026-11-21T15:00:00Z", 1), "2026-11-24T00:00:00.000Z"); // Saturday: all of Monday
    assert.equal(moved("2026-11-22T23:59:59Z", 1), "2026-11-24T00:00:00.000Z");
    assert.equal(moved("2026-11-21T15:00:00Z", 3), "2026-11-26T00:00:00.000Z");
  });

  test("the week is the server's own: late on a Sunday in UTC is Monday in Tokyo and still Sunday in Los Angeles", () => {
    assert.equal(moved("2026-11-22T20:00:00Z", 1, "Asia/Tokyo"), "2026-11-23T20:00:00.000Z");
    assert.equal(moved("2026-11-22T20:00:00Z", 1, "America/Los_Angeles"), "2026-11-24T08:00:00.000Z");
  });

  test("the clocks going back or forward on a weekend cost nothing: time on the working days counts", () => {
    // Berlin, 25 October 2026 (back) and 28 March 2027 (forward), both Sundays.
    assert.equal(moved("2026-10-23T10:00:00Z", 1, "Europe/Berlin"), "2026-10-26T11:00:00.000Z"); // 12:00 there, both days
    assert.equal(moved("2027-03-26T11:00:00Z", 1, "Europe/Berlin"), "2027-03-29T10:00:00.000Z");
  });

  test("where the clocks change at midnight, or on a working day, the days still end and never go backwards", () => {
    // Havana skips from 00:00 to 01:00; Beirut and Cairo change at midnight, Cairo on a Friday; Lord Howe by half an hour.
    for (const timeZone of ["America/Havana", "Asia/Beirut", "Africa/Cairo", "Australia/Lord_Howe", "America/St_Johns", "Asia/Kathmandu", "Pacific/Apia", "UTC"]) {
      for (let start = at("2026-02-20T00:00:00Z"); start < at("2026-12-01T00:00:00Z"); start += 7 * 60 * 60_000 + 13 * 60_000) {
        const one = addWorkingDays(start, 1, timeZone);
        const three = addWorkingDays(start, 3, timeZone);
        assert.ok(one - start >= DAY && one - start <= 3 * DAY + 2 * 60 * 60_000, `${timeZone} ${new Date(start).toISOString()} +1 is ${new Date(one).toISOString()}`);
        assert.ok(three - one >= 2 * DAY && three - start <= 5 * DAY + 2 * 60 * 60_000, `${timeZone} ${new Date(start).toISOString()} +3 is ${new Date(three).toISOString()}`);
        assert.equal(addWorkingDays(start + 60_000, 1, timeZone) >= one, true, `${timeZone} ${new Date(start).toISOString()}`);
      }
    }
  });
});

describe("The two waits", () => {
  test("a person who wrote has waited one working day; the people the inbox wrote to get three", () => {
    assert.deepEqual(ANSWER_DUE_WORKING_DAYS, { you: 1, them: 3 });
    const friday = at("2026-11-20T10:00:00Z");
    assert.equal(new Date(answerDueAt("you", friday, "UTC")).toISOString(), "2026-11-23T10:00:00.000Z");
    assert.equal(new Date(answerDueAt("them", friday, "UTC")).toISOString(), "2026-11-25T10:00:00.000Z");
  });

  test("both leave the lists thirty days after the mail was sent", () => {
    assert.equal(ANSWER_KEPT_DAYS, 30);
    const sent = at("2026-11-20T10:00:00Z");
    assert.equal(answerGoneAt(sent), sent + 30 * DAY);
    assert.equal(answersSince(sent + 30 * DAY), sent);
  });
});
