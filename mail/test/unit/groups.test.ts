/** Which changes may go to a mailbox together (src/groups.ts). */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import type { ProviderOp } from "@usualmail/core";
import { groupsBy, stretches } from "../../src/groups.ts";

const seen = (ref: string): ProviderOp => ({ op: "seen", ref, seen: true });
const trash = (ref: string): ProviderOp => ({ op: "trash", ref });
const places = (ops: ProviderOp[]) => stretches(ops).map((stretch) => stretch.map(({ at }) => at));

describe("changes grouped", () => {
  it("a stretch ends where a message comes again, so its second op waits for its first", () => {
    assert.deepEqual(places([]), []);
    assert.deepEqual(places([seen("a"), seen("b"), trash("c")]), [[0, 1, 2]]);
    assert.deepEqual(places([seen("a"), seen("b"), trash("c"), trash("a"), trash("b")]), [[0, 1, 2], [3, 4]]);
    assert.deepEqual(places([seen("a"), trash("a"), seen("a")]), [[0], [1], [2]]);
  });

  it("groups come in the order of their first item, each at most so many", () => {
    const items = ["b1", "a1", "b2", "b3", "a2", "c1"];
    assert.deepEqual(groupsBy(items, (item) => item[0]!, 2), [["b1", "b2"], ["b3"], ["a1", "a2"], ["c1"]]);
    assert.deepEqual(groupsBy([], String, 2), []);
  });
});
