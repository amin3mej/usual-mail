/** An Outlook provider on a fake Graph, with a clock that only moves when something waits or a test lets time pass. */
import type { MailProvider, OutgoingMessage } from "@usualmail/core";
import { createOutlookProvider, type OutlookProviderOptions } from "../../src/outlook/index.ts";
import { FakeGraph, plainMessage, type FakeGraphOptions, type FakeMessage, type SyncResult, type TestMessage } from "../../src/testing/index.ts";
import type { NewMessage } from "../../src/testing/fake-graph/store.ts";
import type { Clock } from "../../src/web-api.ts";

export const ADDRESS = "me@mail.example";
export const MINUTE = 60_000;
export const HOUR = 60 * MINUTE;
export const DAY = 24 * HOUR;

export class TestClock implements Clock {
  at = Date.parse("2026-03-02T09:00:00Z");
  /** What was waited for, in milliseconds. */
  readonly waits: number[] = [];

  now(): number {
    return this.at;
  }

  async sleep(ms: number): Promise<void> {
    this.waits.push(ms);
    // A loop that only ever waits would otherwise keep a test busy for ever.
    if (this.waits.length > 1000) throw new Error("The test's clock was asked to wait a thousand times");
    this.at += ms;
    await new Promise((resolve) => setImmediate(resolve));
  }

  pass(ms: number): void {
    this.at += ms;
  }
}

export interface Setup {
  clock: TestClock;
  fake: FakeGraph;
  provider: MailProvider;
  /** Another provider for the same mailbox, as after a restart of the server. */
  open(options?: OutlookProviderOptions): MailProvider;
  /** Delivers a small message and gives it back; `age` is how long ago it was received. */
  deliver(subject: string, more?: Partial<TestMessage> & Partial<NewMessage> & { age?: number }): Promise<FakeMessage>;
}

/** The folders are read again on every visit, so a test needn't wait for it. */
export function setup(graph: Partial<FakeGraphOptions> = {}, options: OutlookProviderOptions = {}): Setup {
  const clock = new TestClock();
  const fake = new FakeGraph({ address: ADDRESS, now: () => clock.now(), ...graph });
  const open = (more: OutlookProviderOptions = {}) => {
    const credentials = { ...fake.credentials, refreshToken: fake.tokens.newest };
    return createOutlookProvider(credentials, { fetch: fake.fetch, clock, folderRefreshMs: 0, ...options, ...more });
  };
  return {
    clock,
    fake,
    provider: open(),
    open,
    deliver: async (subject, { age = 0, folder, received, created, isRead, isDraft, categories, conversationId, links, ...message } = {}) => {
      const at = received ?? clock.now() - age;
      const { raw } = plainMessage({ from: "Ann Example <ann@people.example>", to: ADDRESS, subject, body: `Body of ${subject}`, date: new Date(at), ...message });
      return fake.deliver(raw, {
        received: at, created: created ?? at,
        ...(folder !== undefined && { folder }), ...(isRead !== undefined && { isRead }), ...(isDraft !== undefined && { isDraft }),
        ...(categories && { categories }), ...(conversationId !== undefined && { conversationId }), ...(links && { links }),
      });
    },
  };
}

export function subjects(messages: Iterable<{ subject: string }>): string[] {
  return [...messages].map(({ subject }) => subject);
}

/** The subjects of what a run sent whole, in order. */
export function sentWhole(state: SyncResult): string[] {
  return state.upserted.map((ref) => state.view.get(ref)?.subject ?? `gone again: ${ref}`);
}

/** What the server would hold, by subject. */
export function held(state: SyncResult, subject: string) {
  const found = [...state.view.values()].find((message) => message.subject === subject);
  if (!found) throw new Error(`Nothing with the subject "${subject}" is held: ${subjects(state.view.values()).join(", ")}`);
  return found;
}

export function outgoing(more: Partial<OutgoingMessage> = {}): OutgoingMessage {
  return { from: { email: ADDRESS }, to: [{ email: "ann@people.example" }], cc: [], bcc: [], subject: "The plan", text: "Here it is.", ...more };
}

/** The error a promise fails with. */
export async function failure(promise: Promise<unknown>): Promise<Error> {
  try {
    await promise;
  } catch (error) {
    return error as Error;
  }
  throw new Error("It was expected to fail, and didn't");
}
