// Migration 0033 (2026-12-24, answers owed): columns and an index only, so an older version opens the store as before.
// The mail of the last thirty days is looked at once, at the first start after it; nothing else changes.

import assert from "node:assert/strict";
import { cp, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import { createClient } from "@libsql/client";
import { drizzle } from "drizzle-orm/libsql";
import { migrate } from "drizzle-orm/libsql/migrator";
import { schema } from "../src/db/index.ts";
import { toThread } from "../src/service/rows.ts";

const DAY = 24 * 60 * 60_000;

test("adds the columns, marks the last thirty days' mail to be looked at, and changes nothing else", async () => {
  const dir = await mkdtemp(join(tmpdir(), "usual-mail-0033-"));
  try {
    const source = fileURLToPath(new URL("../migrations", import.meta.url));
    const sql = await readFile(join(source, "0033_answers.sql"), "utf8");
    assert.doesNotMatch(sql, /DROP TABLE|__new_|RENAME TO/i, "no table rebuild");
    const older = join(dir, "migrations");
    await cp(source, older, { recursive: true });
    const journal = JSON.parse(await readFile(join(older, "meta/_journal.json"), "utf8")) as { entries: Array<{ tag: string }> };
    journal.entries = journal.entries.filter((entry) => entry.tag < "0033");
    await writeFile(join(older, "meta/_journal.json"), JSON.stringify(journal));
    const client = createClient({ url: `file:${join(dir, "store.db")}` });
    await migrate(drizzle(client), { migrationsFolder: older });
    const thread = (id: string, daysAgo: number, more: { trashed?: number; removed?: number } = {}) => ({
      sql: "INSERT INTO threads (id, inbox_id, thread_key, subject, snippet, participants, last_message_at, message_count, unread, has_attachments, category, screened, done, trashed, removed, sender, created_at) "
        + "VALUES (?, 'inb_a', ?, 'Contract', '', '[]', ?, 1, 1, 0, 'conversation', 0, 0, ?, ?, 'dana@lumen.example', 1)",
      args: [id, id, Date.now() - daysAgo * DAY, more.trashed ?? 0, more.removed ?? 0],
    });
    await client.batch([
      { sql: "INSERT INTO inboxes (id, name, address, color, provider, trust, status, created_at, credentials, version, history_done, sync_cursor, icon, position) VALUES ('inb_a', 'A', 'me@acme.example', '#000000', 'gmail', 'suggest', 'ok', 0, 'x', 1, 1, 'gmail1.e30', 'person', 0)", args: [] },
      thread("a_today", 0), thread("b_last_month", 29), thread("c_too_old", 31), thread("d_trashed", 1, { trashed: 1 }), thread("e_removed", 1, { removed: 1 }),
    ], "write");
    const before = await client.execute("SELECT * FROM threads ORDER BY id");
    await migrate(drizzle(client), { migrationsFolder: source });
    const after = await client.execute("SELECT * FROM threads ORDER BY id");
    assert.deepEqual(after.rows.map((row) => row.answer_look_at), [0, 0, null, null, null]);
    for (const [i, row] of after.rows.entries()) {
      assert.deepEqual([row.answer, row.no_answer_for, row.answer_owed_by, row.answer_ask], [null, null, null, 0]);
      const was = before.rows[i]!;
      assert.deepEqual(Object.fromEntries(Object.entries(row).filter(([key]) => key in was)), { ...was }, "nothing else changed");
    }
    const plan = await client.execute("EXPLAIN QUERY PLAN SELECT answer_look_at FROM threads WHERE answer_look_at IS NOT NULL ORDER BY answer_look_at LIMIT 1");
    assert.ok(plan.rows.some((row) => String(row.detail).includes("threads_answers")), "the next look reads the partial index");
    const rows = await drizzle(client, { schema }).select().from(schema.threads).all();
    assert.ok(rows.every((row) => !("answerOwedBy" in toThread(row))));
    // An older version writes threads without naming the new columns.
    await client.execute(thread("f_older", 0));
    const added = (await client.execute("SELECT answer_look_at, answer_ask FROM threads WHERE id = 'f_older'")).rows[0]!;
    assert.deepEqual([added.answer_look_at, added.answer_ask], [null, 0]);
    client.close();
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
