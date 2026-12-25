// The store on Node: a libSQL file (or memory), migrated on open. Only libSQL's local client: its main entry also
// loads the clients for remote databases (HTTP and WebSocket), which the server never opens, and the bundle and the
// image would carry them and their packages (scripts/build.mjs).

import { createClient } from "@libsql/client/sqlite3";
import { LibSQLPreparedQuery } from "drizzle-orm/libsql/session";
import { drizzle } from "drizzle-orm/libsql/sqlite3";
import { migrate } from "drizzle-orm/libsql/migrator";
import { existsSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { schema, type Database } from "../db/index.ts";
import { errorMessage } from "../util.ts";

/** What the database said to a statement it refused, and which statement that was. Never a value of it. */
export class StoreError extends Error {
  override name = "StoreError";

  constructor(statement: string, cause: unknown) {
    super(`The server's database failed (${named(statement)}): ${errorMessage(cause)}`, { cause });
  }
}

/** A statement by its first word and its first table: "insert threads". */
function named(statement: string): string {
  const verb = /^\s*(\w+)/.exec(statement)?.[1]?.toLowerCase() ?? "statement";
  const table = /\b(?:into|update|from)\s+"?(\w+)/i.exec(statement)?.[1];
  return table ? `${verb} ${table}` : verb;
}

/** Where Drizzle runs a statement, and puts its values into the words of the error when it fails. */
interface Running {
  queryWithCache<T>(statement: string, values: unknown[], run: () => Promise<T>): Promise<T>;
}

// Those words go into the log and into what an inbox says of itself, and the values are mail; what the database said
// is left out of them. So the store's own error takes that one's place (test/store-errors.test.ts). The Durable Object's
// driver passes the database's error on as it is.
(LibSQLPreparedQuery.prototype as unknown as Running).queryWithCache = async (statement, _values, run) => {
  try {
    return await run();
  } catch (error) {
    throw new StoreError(statement, error);
  }
};

/** migrations/ sits two levels up from src/node/ and one level up from the bundle in dist/. */
function migrationsFolder(): string {
  for (const relative of ["../../migrations", "../migrations"]) {
    const path = fileURLToPath(new URL(relative, import.meta.url));
    if (existsSync(`${path}/meta/_journal.json`)) return path;
  }
  throw new Error("Can't find the migrations folder next to the server");
}

/** `url` is "file:<path>" or ":memory:". One connection, so writes never wait on each other's locks. */
export async function openDatabase(url: string): Promise<{ db: Database; close(): void }> {
  const client = createClient({ url, concurrency: 1 });
  if (url.startsWith("file:")) await client.execute("PRAGMA journal_mode = WAL");
  await client.execute("PRAGMA foreign_keys = ON");
  const db = drizzle(client, { schema });
  await migrate(db, { migrationsFolder: migrationsFolder() });
  return { db, close: () => client.close() };
}
