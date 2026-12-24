// The demo's sender with a long history: one page of it, and what the sample's lists hold stays as it was.

import assert from "node:assert/strict";
import { test } from "node:test";
import sampleJson from "@usualmail/core/fixtures/sample.json" with { type: "json" };
import type { SampleData } from "@usualmail/core";
import { aesGcmSecrets, demoModels, demoProviders, MailServer, MemoryEventBus, seedSample, webRandom, type Host } from "../src/index.ts";
import { withPastIssues } from "../src/demo/issues.ts";
import { openDatabase } from "../src/node/db.ts";
import { ManualClock } from "../src/testing/index.ts";

const sample = sampleJson as SampleData;

test("a newsletter's past issues: a sender's whole history to act on at once", async () => {
  const store = await openDatabase(":memory:");
  const clock = new ManualClock(Date.parse(sample.now));
  const host: Host = {
    db: store.db,
    clock,
    scheduler: clock,
    random: webRandom,
    events: new MemoryEventBus(),
    secrets: await aesGcmSecrets(webRandom.bytes(32), webRandom),
    log: { info: () => {}, error: () => {} },
  };
  const demo = demoProviders(() => clock.now());
  const server = await MailServer.create(host, { providers: demo.providers, models: demoModels(sample), aiHistory: false });
  const data = withPastIssues(sample, 90);
  await seedSample(host, demo, data, 0);
  await server.reload();
  await server.start();
  await server.whenIdle();
  const code = await server.ownerPairingCode();
  const person = (await server.authenticate((await server.pair({ code: code!.code, name: "Demo Mac" })).token))!;

  const from = { inboxId: "inb_northwind", address: "issue@weeklybuild.example" };
  const mail = await server.senderMail(person, from);
  assert.deepEqual([mail.threads, mail.messages, mail.open, mail.unread, mail.standing], [91, 91, 3, 1, "let_in"]);
  assert.equal(mail.lastAt, "2026-11-15T16:00:00Z");
  const page = await server.senderThreads(person, { ...from, limit: 3 });
  assert.deepEqual(page.items.map((thread) => thread.subject), ["The Weekly Build, issue 212", "The Weekly Build, issue 211", "The Weekly Build, issue 210"]);

  const home = await server.home(person, {});
  assert.ok(home.items.every((thread) => !thread.id.startsWith("thr_issue_")));
  const result = await server.actOnSender(person, { ...from, action: { kind: "trash" } });
  assert.equal(result.changed, 91);
  await server.whenIdle();
  assert.equal(demo.mailboxes.get("hello@northwind.example")!.messages().filter((m) => m.from.email === from.address && !m.placement.trashed).length, 0);
  assert.equal((await server.undoBatch(person, result.batch!)).undone, 91);
  await server.stop();
  store.close();
});
