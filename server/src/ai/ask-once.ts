// A request to the AI that a person waits for (a search asked in a sentence, a draft): at most so many a minute from one
// device, never sent twice, and given up on after a while.

import { ServiceError, type Caller } from "@usualmail/core";
import type { Ctx } from "../service/context.ts";
import type { AiModels, AiObjectAnswer, ObjectRequest } from "./models.ts";

const MINUTE = 60_000;

/**
 * At most `perMinute` asks from one device in a minute, each a request to the person's AI account; `rate_limited` with
 * `words` beyond, with the wait. In memory: a restart forgets it.
 */
export function askLimit(perMinute: number, words: string): (ctx: Ctx, caller: Caller) => void {
  const asked = new WeakMap<Ctx, Map<string, number[]>>();
  return (ctx, caller) => {
    const device = caller.actor.kind === "person" ? caller.actor.deviceId : "-";
    let byDevice = asked.get(ctx);
    if (!byDevice) asked.set(ctx, byDevice = new Map());
    const now = ctx.now();
    const recent = (byDevice.get(device) ?? []).filter((at) => at > now - MINUTE);
    if (recent.length >= perMinute) {
      const retryAfter = Math.max(1, Math.ceil((recent[0]! + MINUTE - now) / 1000));
      throw new ServiceError("rate_limited", words, { retryAfter });
    }
    recent.push(now);
    byDevice.set(device, recent);
  };
}

/**
 * The service's answer, or "too_long" once `timeoutMs` is over. Throws what the access throws. A request given up on is
 * aborted and ends by itself; nothing waits for it but a stop of the server.
 */
export async function askOnce(ctx: Ctx, models: AiModels, request: ObjectRequest, timeoutMs: number): Promise<AiObjectAnswer | "too_long"> {
  const abort = new AbortController();
  let cancel = () => {};
  const tooLong = new Promise<"too_long">((resolve) => {
    cancel = ctx.host.scheduler.setTimer(timeoutMs, () => resolve("too_long"));
  });
  const sent = models.extract({ ...request, signal: abort.signal });
  ctx.background(sent.catch(() => undefined));
  try {
    const answer = await Promise.race([sent, tooLong]);
    if (answer === "too_long") abort.abort();
    return answer;
  } finally {
    cancel();
  }
}
