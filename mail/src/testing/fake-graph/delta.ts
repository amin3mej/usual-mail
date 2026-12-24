/**
 * The delta query of one folder's messages as Microsoft documents it: a first round with everything in the folder, then
 * rounds of what changed since; "nextLink" pages and a "deltaLink" at a round's end; removals for mail deleted or moved
 * out. Where the documentation leaves room, this takes the harder case: a changed message comes with its id and only
 * the property that changed, and a filtered query stops at its cap for good, however many rounds it takes.
 */
import { randomBytes } from "node:crypto";
import type { FakeMailbox, FakeMessage, FolderChange } from "./store.ts";

export interface DeltaOptions {
  /** How many messages a filtered query returns in all. */
  filterCap: number;
  /** Every selected property on a changed message, not only the one that changed. */
  wholeEntries: boolean;
  /**
   * Says nothing of a message that comes back to a folder it has left, which Microsoft lists as a known issue: neither
   * when both happen between two rounds, nor in a later round, once its leaving was told.
   */
  missesReturns: boolean;
}

interface Round {
  folder: string;
  select: string | undefined;
  /** `$filter=receivedDateTime ge`: milliseconds. */
  from: number | undefined;
  /** Messages a filtered query has returned so far, in every round. */
  given: number;
  /** A round under way: what is left of it, and where the next one begins. */
  left?: Array<{ id: string; kinds: Set<FolderChange["kind"]> | "whole" }>;
  until?: number;
  /** Between rounds: what changed after this is the next one's. */
  after?: number;
}

export interface DeltaPage {
  value: Array<Record<string, unknown>>;
  next?: string;
  delta?: string;
}

export class DeltaQuery {
  readonly #mailbox: FakeMailbox;
  readonly #options: DeltaOptions;
  readonly #rounds = new Map<string, Round>();

  constructor(mailbox: FakeMailbox, options: DeltaOptions) {
    this.#mailbox = mailbox;
    this.#options = options;
  }

  /** Every link given so far no longer works; for one folder only when it is named. */
  expire(folder?: string): void {
    for (const [token, round] of this.#rounds) if (folder === undefined || round.folder === folder) this.#rounds.delete(token);
  }

  /** A folder's first round. */
  first(folder: string, select: string | undefined, from: number | undefined): string {
    return this.#keep({ folder, select, from, given: 0 });
  }

  folderOf(token: string): string | undefined {
    return this.#rounds.get(token)?.folder;
  }

  /** The page a link stands for, or undefined when the link is no longer known. `show` gives a message's properties. */
  page(
    token: string,
    size: number,
    idOf: (message: FakeMessage) => string,
    show: (message: FakeMessage, select: string | undefined) => Record<string, unknown>,
  ): DeltaPage | undefined {
    const round = this.#rounds.get(token);
    if (!round) return undefined;
    const mailbox = this.#mailbox;
    const until = round.until ?? mailbox.seq;
    let left = round.left ?? this.#collect(round, until);
    const value: DeltaPage["value"] = [];
    let given = round.given;
    while (left.length && value.length < size) {
      const [{ id, kinds }, ...rest] = left as [(typeof left)[number], ...typeof left];
      left = rest;
      const message = mailbox.messages.get(id);
      if (!message || message.folder !== round.folder) {
        // Gone since the round began: the next round says so.
        if (kinds !== "whole") value.push({ "@odata.type": "#microsoft.graph.message", id, "@removed": { reason: "deleted" } });
        continue;
      }
      const entering = kinds === "whole" || kinds.has("in");
      if (round.from !== undefined && entering) {
        if (message.received < round.from || given >= this.#options.filterCap) continue;
        given++;
      }
      if (entering || this.#options.wholeEntries) value.push(show(message, round.select));
      else value.push({ "@odata.type": "#microsoft.graph.message", ...show(message, [...kinds].join(",")), id: idOf(message) });
    }
    const { folder, select, from } = round;
    if (left.length) return { value, next: this.#keep({ folder, select, from, given, left, until }) };
    return { value, delta: this.#keep({ folder, select, from, given, after: until }) };
  }

  #collect(round: Round, until: number): NonNullable<Round["left"]> {
    if (round.after === undefined) return this.#mailbox.in(round.folder).map(({ id }) => ({ id, kinds: "whole" as const }));
    const changes = new Map<string, FolderChange["kind"][]>();
    for (const { id, kind } of this.#mailbox.changes(round.folder, round.after, until)) changes.set(id, [...(changes.get(id) ?? []), kind]);
    const everLeft = new Set(this.#mailbox.changes(round.folder, 0, until).filter(({ kind }) => kind === "out").map(({ id }) => id));
    return [...changes].filter(([id, kinds]) => {
      const there = this.#mailbox.messages.get(id)?.folder === round.folder;
      // Came and went between the rounds: nothing to say.
      if (!there && kinds.includes("in") && kinds.indexOf("in") < kinds.indexOf("out")) return false;
      return !(there && this.#options.missesReturns && kinds.includes("in") && everLeft.has(id));
    }).map(([id, kinds]) => ({ id, kinds: new Set(kinds) }));
  }

  #keep(round: Round): string {
    // The same place has the same link, so a quiet mailbox gives the same answer again.
    if (round.after !== undefined) {
      for (const [token, known] of this.#rounds) {
        const alike = known.folder === round.folder && known.select === round.select && known.from === round.from && known.given === round.given;
        if (!alike || known.after === undefined) continue;
        const [from, to] = [Math.min(known.after, round.after), Math.max(known.after, round.after)];
        if (this.#mailbox.changes(round.folder, from, to).length === 0) return token;
      }
    }
    const token = randomBytes(48).toString("base64url");
    this.#rounds.set(token, round);
    return token;
  }
}
