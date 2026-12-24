/**
 * Changes a mailbox can take together: acting on many mails at once asks the same of hundreds of messages, and one
 * request for all of them is what a mailbox's limits leave room for (docs/contract-sync.md, "Write-back").
 */
import type { ProviderOp } from "@usualmail/core";

/** One op of an `apply` call and its place there, so its result goes back there. */
export interface Asked<Op extends ProviderOp = ProviderOp> {
  op: Op;
  at: number;
}

/**
 * The ops in stretches that name no message twice, in their order. Within one, ops may go in any order and together;
 * a second op on a message (its flag, then its place) waits for the stretch with the first, whose ref it still uses.
 */
export function stretches(ops: readonly ProviderOp[]): Asked[][] {
  const out: Asked[][] = [];
  let refs = new Set<string>();
  for (const [at, op] of ops.entries()) {
    if (at === 0 || refs.has(op.ref)) {
      out.push([]);
      refs = new Set();
    }
    refs.add(op.ref);
    out.at(-1)!.push({ op, at });
  }
  return out;
}

/** Items that share a key, in the order each key first comes, at most `most` in a group. */
export function groupsBy<T>(items: readonly T[], keyOf: (item: T) => string, most: number): T[][] {
  const byKey = new Map<string, T[][]>();
  for (const item of items) {
    const key = keyOf(item);
    const groups = byKey.get(key);
    if (!groups) byKey.set(key, [[item]]);
    else if (groups.at(-1)!.length < most) groups.at(-1)!.push(item);
    else groups.push([item]);
  }
  return [...byKey.values()].flat();
}
