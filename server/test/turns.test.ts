// Long work on the store goes a part at a time (`service/turns.ts`): each part has the lock to itself, and what waits
// for it meanwhile is answered in between.

import assert from "node:assert/strict";
import { test } from "node:test";
import { setTimeout as wait } from "node:timers/promises";
import type { Ctx } from "../src/service/context.ts";
import { AT_ONCE, inTurns } from "../src/service/turns.ts";
import { Mutex } from "../src/util.ts";

test("each part of long work has the lock to itself, and others go in between", async () => {
  const lock = new Mutex();
  const items = Array.from({ length: 2 * AT_ONCE + 1 }, (_, index) => index);
  const seen: number[] = [];
  const order: string[] = [];
  await inTurns({ lock } as Ctx, items, async (part) => {
    const name = `part of ${part.length}`;
    if (!seen.length) void lock.run(async () => void order.push("another call"));
    order.push(`${name} begins`);
    await wait(2);
    seen.push(...part);
    order.push(`${name} ends`);
  });
  assert.deepEqual(seen, items);
  assert.deepEqual(order, [
    `part of ${AT_ONCE} begins`, `part of ${AT_ONCE} ends`, "another call",
    `part of ${AT_ONCE} begins`, `part of ${AT_ONCE} ends`, "part of 1 begins", "part of 1 ends",
  ]);
});

test("nothing to do takes no turn", async () => {
  await inTurns({} as Ctx, [], () => assert.fail("no part"));
});
