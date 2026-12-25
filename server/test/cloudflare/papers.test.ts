// An inbox's receipts and invoices of a month in workerd (docs/contract-papers.md): listed by the Durable Object's own
// SQLite within its limits on a statement, and their files fetched from the mailbox one after another.

import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import { messageWithAttachments, plainMessage } from "../../../mail/src/testing/index.ts";
import { ADDRESS, BASE, connectGmail, startServer, until, type TestServer } from "./harness.ts";

const COUNT = 130;
const HOUR = 60 * 60_000;

let server: TestServer;
let token = "";
let query = "";

const papers = async (more = "") => server.call("GET", `/v1/papers?${query}${more}`, undefined, token);

before(async () => {
  server = await startServer();
  token = (await server.pair()).token;
  for (let i = 0; i < COUNT; i++) {
    const mail = { from: "Paperloop <billing@paperloop.example>", to: ADDRESS, subject: `Invoice ${i}`, body: "€49.00, see the file." };
    await server.fake.deliver(messageWithAttachments(mail, [{ filename: `Invoice-${i}.pdf`, mimeType: "application/pdf", content: new TextEncoder().encode(`%PDF ${i}`) }]).raw);
  }
  await server.fake.deliver(plainMessage({ from: "Ann <ann@people.example>", to: ADDRESS, subject: "Lunch", body: "Thursday?" }).raw);
  const inbox = await connectGmail(server, token);
  query = new URLSearchParams({
    inboxId: inbox.id, after: new Date(Date.now() - HOUR).toISOString(), before: new Date(Date.now() + HOUR).toISOString(),
  }).toString();
  await until("the first sync", async () => (await papers()).body.missing?.unsorted === COUNT + 1, 60_000);
  const threads: string[] = [];
  for (let cursor = ""; ;) {
    const { body } = await server.call("GET", `/v1/search?hasAttachment=true&limit=200${cursor}`, undefined, token);
    threads.push(...body.items.map(({ id }: { id: string }) => id));
    if (!body.nextCursor) break;
    cursor = `&cursor=${encodeURIComponent(body.nextCursor)}`;
  }
  const filed = await server.call("POST", "/v1/actions", { threadIds: threads, action: { kind: "categorize", category: "invoice" } }, token);
  assert.equal(filed.status, 200, JSON.stringify(filed.body));
});

after(async () => {
  await server?.stop();
});

test("every invoice of the time with its file, more than a hundred at once, and what is missing", async () => {
  const { status, body } = await papers("&limit=200");
  assert.equal(status, 200, JSON.stringify(body));
  assert.equal(body.items.length, COUNT);
  assert.equal(body.nextCursor, undefined);
  assert.deepEqual([body.missing.screened, body.missing.unsorted, typeof body.missing.heldSince], [0, 1, "string"]);
  assert.equal(new Set(body.items.map(({ files }: { files: Array<{ filename: string }> }) => files[0]!.filename)).size, COUNT);
});

test("a file of it comes from the mailbox", async () => {
  const [paper] = (await papers("&limit=1")).body.items;
  const answer = await server.mf.dispatchFetch(`${BASE}/v1/messages/${paper.messageId}/attachments/${paper.files[0].id}`, { headers: { authorization: `Bearer ${token}` } });
  assert.equal(answer.status, 200);
  assert.equal(await answer.text(), `%PDF ${paper.subject.slice("Invoice ".length)}`);
});
