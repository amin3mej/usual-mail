// Sending on Cloudflare (docs/contract-sending.md): a draft's file kept in the Durable Object's SQLite a part a row, over
// a megabyte, a send held for a second and gone out by the object's own timer, whole, through Gmail; and the smaller limit
// on files the Worker says.

import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import { plainMessage } from "../../../mail/src/testing/index.ts";
import { ADDRESS, BASE, connectGmail, startServer, until, type TestServer } from "./harness.ts";

let server: TestServer;
let token = "";
let inboxId = "";

before(async () => {
  server = await startServer();
  token = (await server.pair()).token;
  await server.fake.deliver(plainMessage({ from: "Dana <dana@lumen.example>", to: ADDRESS, subject: "Plans", body: "When?" }).raw);
  inboxId = (await connectGmail(server, token)).id;
  await until("the first sync", async () => (await server.call("GET", "/v1/inboxes", undefined, token)).body[0]?.status === "ok");
});
after(() => server?.stop());

const upload = (id: string, name: string, bytes: Uint8Array) => server.mf.dispatchFetch(`${BASE}/v1/drafts/${id}/files?name=${name}`, {
  method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/pdf" }, body: bytes,
});

test("a held mail with a file over a megabyte goes out whole by the object's timer", async () => {
  const draft = (await server.call("POST", "/v1/drafts", { inboxId, to: [{ email: "dana@lumen.example" }], subject: "With a file", body: "Here." }, token)).body;
  const bytes = Uint8Array.from({ length: 1_500_000 }, (_, i) => (i * 31 + 7) % 256);
  const added = await upload(draft.id, "offer.pdf", bytes);
  assert.equal(added.status, 200);
  const [file] = (await added.json() as { files: Array<{ id: string; size: number }> }).files;
  assert.equal(file!.size, bytes.length);
  assert.equal((await server.sql<{ n: number }>("SELECT count(*) AS n FROM draft_file_parts"))[0]!.n, 2, "a part a row");
  const back = await server.mf.dispatchFetch(`${BASE}/v1/drafts/${draft.id}/files/${file!.id}`, { headers: { authorization: `Bearer ${token}` } });
  assert.deepEqual(Buffer.from(await back.arrayBuffer()), Buffer.from(bytes));
  const held = await server.call("POST", `/v1/drafts/${draft.id}/send`, { undoSeconds: 1 }, token);
  assert.equal(held.body.state, "queued");
  // Sent, its row is gone; refused, it stays and says why.
  const rows = await until("the mail to go out", async () => {
    const drafts = await server.sql<{ state: string; error: string | null }>("SELECT state, error FROM drafts");
    return (drafts.length === 0 || drafts[0]!.state === "failed") && { drafts };
  });
  assert.deepEqual(rows.drafts, []);
  const found = await until("the sent copy", async () => {
    const items = (await server.call("GET", "/v1/search?q=file", undefined, token)).body.items;
    return items.length === 1 && items;
  });
  const [message] = (await server.call("GET", `/v1/threads/${found[0].id}`, undefined, token)).body.messages;
  assert.deepEqual([message.outgoing, message.attachments[0].filename, message.attachments[0].size, message.attachments[0].inline], [true, "offer.pdf", bytes.length, false]);
  assert.equal((await server.sql<{ n: number }>("SELECT count(*) AS n FROM draft_file_parts"))[0]!.n, 0, "gone from the store once sent");
  assert.deepEqual(server.logged(/error|failed/i), []);
});

test("the Worker says how much it sends, and refuses more in words", async () => {
  const limit = (await server.call("GET", "/v1/info")).body.sending.maxFilesBytes;
  assert.equal(limit, 10 * 1024 * 1024);
  const draft = (await server.call("POST", "/v1/drafts", { inboxId, to: [], subject: "Big", body: "" }, token)).body;
  // Each within the limit, so the whole body is read; together over it.
  assert.equal((await upload(draft.id, "one.pdf", new Uint8Array(6 * 1024 * 1024))).status, 200);
  const res = await upload(draft.id, "two.pdf", new Uint8Array(6 * 1024 * 1024));
  assert.equal(res.status, 400);
  assert.equal((await res.json() as { error: { message: string } }).error.message, "These files are too large to send: 12 MB together, and this server sends at most 10 MB");
});
