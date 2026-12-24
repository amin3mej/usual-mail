/** Graph's times: whole seconds, in UTC. */

export function secondsOf(time: string | undefined): number | undefined {
  const at = time === undefined ? Number.NaN : Date.parse(time);
  return Number.isNaN(at) ? undefined : Math.floor(at / 1000);
}

/** A second as a filter writes it. */
export function timeOf(seconds: number): string {
  return `${new Date(seconds * 1000).toISOString().slice(0, 19)}Z`;
}

/**
 * The latest time a message carries: when it was received, made in the mailbox (mail brought in later keeps the time it
 * was once received) or sent (a draft written long ago). Undefined when Graph left some out, so nothing can be said.
 * A sender can write any time as sent, so one still to come counts for nothing.
 */
export function newestOf(message: { receivedDateTime?: string; createdDateTime?: string; sentDateTime?: string }, now: number): number | undefined {
  const received = secondsOf(message.receivedDateTime);
  const created = secondsOf(message.createdDateTime);
  if (received === undefined || created === undefined) return undefined;
  const sent = secondsOf(message.sentDateTime);
  return Math.max(received, created, sent !== undefined && sent <= now / 1000 ? sent : 0);
}
