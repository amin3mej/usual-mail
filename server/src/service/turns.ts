// Long work on the store, a part at a time: each part has a turn of the lock of its own, so other calls are answered
// while thousands of threads change.

import type { Ctx } from "./context.ts";

/** How many threads, or records, one turn takes. */
export const AT_ONCE = 100;

/** Runs `work` on parts of `items`, in order. What waits for the lock meanwhile goes in between. */
export async function inTurns<T>(ctx: Ctx, items: readonly T[], work: (part: T[]) => Promise<void>): Promise<void> {
  for (let at = 0; at < items.length; at += AT_ONCE) {
    // A turn of the event loop too: the store's driver answers at once, so its awaits alone never yield to a request.
    if (at > 0) await new Promise<void>((resolve) => setTimeout(resolve, 0));
    await ctx.lock.run(() => work(items.slice(at, at + AT_ONCE)));
  }
}
