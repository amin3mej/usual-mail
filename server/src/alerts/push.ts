// Handing alerts to the relay for the phones that asked (docs/contract-alerts.md, "Reaching an iPhone"). What a phone gave
// is kept sealed on its device's row; an answer that says it is no longer good drops it.

import { ServiceError, type Caller, type MailAlert, type PushRegistered, type PushRegistration, type PushResult, type PushTest, type RelaySend, type RelaySent } from "@usualmail/core";
import { and, eq, isNotNull, isNull } from "drizzle-orm";
import { devices } from "../db/index.ts";
import { requirePerson } from "../service/access.ts";
import type { Ctx } from "../service/context.ts";
import { check, PushRegistrationSchema } from "../service/schemas.ts";
import { errorMessage, iso } from "../util.ts";
import { collapseId, sealAlert } from "./seal.ts";

/** When a send that didn't go through is tried again. */
export const RETRIES_MS = [2_000, 10_000] as const;
const TIMEOUT_MS = 10_000;
const RESULTS: readonly PushResult[] = ["sent", "gone", "refused", "limited", "failed"];

/** Under the lock. */
export async function registerPush(ctx: Ctx, caller: Caller, input: PushRegistration): Promise<PushRegistered> {
  const id = ownDevice(caller);
  const { relay, ticket, key } = check(PushRegistrationSchema, input, "Registration");
  const given = JSON.stringify({ relay: new URL(relay).origin, ticket, key });
  const row = await ctx.db.select({ push: devices.push }).from(devices).where(eq(devices.id, id)).get();
  const kept = Boolean(row?.push) && await ctx.host.secrets.open(row!.push!, id).catch(() => null) === given;
  if (!kept) await ctx.db.update(devices).set({ push: await ctx.host.secrets.seal(given, id) }).where(eq(devices.id, id));
  return { kept };
}

/** Under the lock. */
export async function removePush(ctx: Ctx, caller: Caller): Promise<void> {
  await ctx.db.update(devices).set({ push: null }).where(eq(devices.id, ownDevice(caller)));
}

export async function testPush(ctx: Ctx, caller: Caller): Promise<PushTest> {
  const id = ownDevice(caller);
  const row = await ctx.db.select({ push: devices.push }).from(devices).where(eq(devices.id, id)).get();
  if (!row?.push) throw new ServiceError("conflict", "Alerts don't reach this device yet: turn them on in its settings");
  const now = ctx.now();
  return send(ctx, { id, push: row.push }, {
    id: ctx.id("alr"), kind: "person", inboxId: "", title: "Alerts are on", body: "Mail that matters reaches this phone like this.", at: iso(now),
  });
}

function ownDevice(caller: Caller): string {
  requirePerson(caller, "choose how alerts reach a device");
  if (caller.actor.kind !== "person") throw new ServiceError("not_found", "No device belongs to this token");
  return caller.actor.deviceId;
}

/** A phone that asked for alerts and is still paired. */
const reachable = and(isNotNull(devices.push), isNull(devices.revokedAt));

interface Phone {
  id: string;
  /** Its sealed registration. */
  push: string;
}

/** Sends alerts to every phone that asked, each on its own, trying a send that failed twice more. */
export class Pushes {
  readonly #ctx: Ctx;
  readonly #track: (work: Promise<unknown>) => void;
  readonly #waiting = new Set<() => void>();

  constructor(ctx: Ctx, track: (work: Promise<unknown>) => void) {
    this.#ctx = ctx;
    this.#track = track;
  }

  async alert(alert: MailAlert): Promise<void> {
    const phones = await this.#ctx.db.select({ id: devices.id }).from(devices).where(reachable);
    await Promise.all(phones.map(({ id }) => this.#attempt(id, alert, 0)));
  }

  stop(): void {
    for (const cancel of this.#waiting) cancel();
    this.#waiting.clear();
  }

  async #attempt(id: string, alert: MailAlert, attempt: number): Promise<void> {
    const ctx = this.#ctx;
    // Read each time: between two tries the phone may have given another registration, or been removed.
    const phone = await ctx.db.select({ push: devices.push }).from(devices).where(and(eq(devices.id, id), reachable)).get();
    if (!phone?.push) return;
    const { result, detail } = await send(ctx, { id, push: phone.push }, alert);
    if (result === "sent") return;
    const wait = result === "limited" || result === "failed" ? RETRIES_MS[attempt] : undefined;
    if (wait === undefined) {
      ctx.host.log.info(`An alert didn't reach ${id}: ${detail ?? result}`);
      return;
    }
    const cancel = ctx.host.scheduler.setTimer(wait, () => {
      this.#waiting.delete(cancel);
      this.#track(this.#attempt(id, alert, attempt + 1));
    });
    this.#waiting.add(cancel);
  }
}

/** One send. A registration the relay or Apple no longer takes is dropped, unless the phone gave a newer one meanwhile. */
async function send(ctx: Ctx, phone: Phone, alert: MailAlert): Promise<PushTest> {
  let sent: RelaySent;
  try {
    const { relay, ticket, key } = JSON.parse(await ctx.host.secrets.open(phone.push, phone.id)) as PushRegistration;
    const body: RelaySend = {
      ticket,
      sealed: await sealAlert(alert, key, ctx.host.random),
      ...(alert.threadId && { collapse: await collapseId(alert.threadId, key) }),
    };
    const response = await (ctx.relayFetch ?? fetch)(`${relay}/v1/send`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(body),
      redirect: "manual",
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    sent = await answer(response);
  } catch (error) {
    // Its message names the relay at most: nothing of the alert is in it.
    return { result: "failed", detail: `The relay couldn't be reached: ${errorMessage(error)}` };
  }
  if (sent.result === "gone" || sent.result === "refused") {
    await ctx.lock.run(() => ctx.db.update(devices).set({ push: null }).where(and(eq(devices.id, phone.id), eq(devices.push, phone.push))));
  }
  return sent;
}

async function answer(response: Response): Promise<RelaySent> {
  const said = (await response.json().catch(() => null)) as Partial<RelaySent> | null;
  if (said && RESULTS.includes(said.result as PushResult)) {
    return { result: said.result!, ...(typeof said.detail === "string" && { detail: said.detail.slice(0, 200) }) };
  }
  return { result: response.status === 429 ? "limited" : "failed", detail: `The relay answered ${response.status}` };
}
