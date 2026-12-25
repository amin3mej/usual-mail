// A statement the database refuses, as on a full disk: what the log, the inbox and an agent hear of it is what the
// database said, and nothing of the mail being stored.
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { inspect } from "node:util";
import { eq, sql } from "drizzle-orm";
import { messages } from "../src/db/index.ts";
import { StoreError } from "../src/node/db.ts";
import { historyFromKnown, makeServer, type TestServer } from "./helpers.ts";

const MAIL = /482913|Zephyr|quaybank/i;
const WHY = /database or disk is full/;

/** From here on the store takes nothing new into `table`. */
const full = (t: TestServer, table: string) =>
  t.host.db.run(sql.raw(`CREATE TRIGGER full BEFORE INSERT ON ${table} BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END`));

describe("a statement the database refuses", () => {
  it("is logged and said by its reason, without the mail it was about", async () => {
    const t = await makeServer();
    const { inbox, mailbox } = await t.connect({ address: "me@full.example", history: [historyFromKnown], agentAccess: true });
    const agent = (await t.agent([inbox.id])).caller;
    await full(t, "threads");
    mailbox.deliver({
      from: { name: "Quay Bank", email: "no-reply@quaybank.example" }, automated: true,
      subject: "482913 is your Zephyr code", text: "Your code is 482913.",
    });
    for (let round = 0; round < 12; round++) {
      await t.server.syncInbox(t.person, inbox.id).catch((error: Error) => t.errors.push(inspect(error)));
      await t.server.whenIdle();
      await t.tick(10 * 60_000);
    }
    assert.ok(t.errors.length > 0 && t.errors.every((line) => !MAIL.test(line)), t.errors.find((line) => MAIL.test(line)));
    assert.ok(t.errors.some((line) => WHY.test(line)));
    for (const caller of [t.person, agent]) {
      const shown = (await t.server.listInboxes(caller)).find((one) => one.id === inbox.id)!;
      assert.equal(shown.status, "needs_attention");
      assert.match(shown.statusDetail ?? "", WHY);
      assert.doesNotMatch(shown.statusDetail ?? "", MAIL);
    }
    await t.close();
  });

  it("names the statement and keeps what the database said, however it is asked", async () => {
    const t = await makeServer();
    const { inbox } = await t.connect({ address: "me@words.example", history: [historyFromKnown] });
    const secret = "482913 is your Zephyr code";
    const { db } = t.host;
    const [stored] = await db.select({ id: messages.id }).from(messages).limit(1).all();
    await db.run(sql.raw("CREATE TRIGGER held BEFORE UPDATE ON messages BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END"));
    const change = () => db.update(messages).set({ subject: secret }).where(eq(messages.id, stored!.id));
    const asked: [string, () => Promise<unknown>][] = [
      ["update messages", async () => await change()],
      ["update messages", async () => await change().run()],
      ["update messages", async () => await db.run(sql`UPDATE messages SET subject = ${secret} WHERE id = ${stored!.id}`)],
      ["select nowhere", async () => await db.all(sql`SELECT 1 FROM nowhere WHERE a = ${secret}`)],
      ["select nowhere", async () => await db.get(sql`SELECT 1 FROM nowhere WHERE a = ${secret}`)],
      ["select nowhere", async () => await db.values(sql`SELECT 1 FROM nowhere WHERE a = ${secret}`)],
    ];
    for (const [statement, run] of asked) {
      await assert.rejects(run, (error: Error) => {
        assert.ok(error instanceof StoreError);
        assert.ok(error.message.startsWith(`The server's database failed (${statement}): SQLITE_`), error.message);
        assert.match(error.message, statement.startsWith("update") ? WHY : /no such table: nowhere/);
        assert.doesNotMatch(inspect(error, { depth: 10 }), MAIL);
        assert.ok(error.cause instanceof Error, "the driver's own error comes along");
        return true;
      });
    }
    // A batch gives the driver's own error, which holds no value either.
    await assert.rejects(db.batch([change()]), (error: Error) => WHY.test(error.message) && !MAIL.test(inspect(error, { depth: 10 })));
    assert.ok(inbox);
    await t.close();
  });
});
