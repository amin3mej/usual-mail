/**
 * Requests in flight, for one mailbox: Outlook answers one app at most four at a time per mailbox, and Graph works
 * through a batch four parts at a time, so a batch takes as many slots as it has parts, up to all four. When Microsoft
 * says to wait, every request of the mailbox waits, since each one made meanwhile counts against the limit too.
 */
import type { Clock } from "../web-api.ts";

/** Microsoft's limit for one app and one mailbox (docs/agents/mail-outlook.md, "What Microsoft documents"). */
export const REQUESTS_AT_ONCE = 4;

export class Slots {
  readonly size: number;
  readonly #clock: Clock;
  #free: number;
  #waiting: Array<{ weight: number; go: () => void }> = [];
  #pausedUntil = 0;

  constructor(clock: Clock, size = REQUESTS_AT_ONCE) {
    this.size = size;
    this.#clock = clock;
    this.#free = size;
  }

  /** Runs `task` once `weight` slots are free, in the order asked for. */
  async run<T>(weight: number, task: () => Promise<T>): Promise<T> {
    const taken = Math.min(this.size, Math.max(1, weight));
    // Behind anyone already waiting, so a batch that needs every slot isn't passed for ever by single requests.
    if (this.#waiting.length || this.#free < taken) await new Promise<void>((go) => this.#waiting.push({ weight: taken, go }));
    else this.#free -= taken;
    try {
      for (let wait = this.#pausedUntil - this.#clock.now(); wait > 0; wait = this.#pausedUntil - this.#clock.now()) await this.#clock.sleep(wait);
      return await task();
    } finally {
      this.#free += taken;
      while (this.#waiting.length && this.#waiting[0]!.weight <= this.#free) {
        const next = this.#waiting.shift()!;
        this.#free -= next.weight;
        next.go();
      }
    }
  }

  /** No request starts for this long. */
  pause(ms: number): void {
    this.#pausedUntil = Math.max(this.#pausedUntil, this.#clock.now() + ms);
  }
}
