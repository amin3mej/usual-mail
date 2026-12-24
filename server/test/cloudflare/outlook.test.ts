// Outlook in workerd, from mail's fakes of Microsoft's sign-in and Graph outside the isolate: signing in with a
// registration of the person's own (a public client, so no secret), a first sync, a mail over the small-memory limit read
// from Graph's fields with its file still there to open, done and its undo, and the newest refresh token kept through a
// reset of the object: the fake refuses each one it has replaced.

import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { after, before, test } from "node:test";
import { Response as MiniflareResponse, type Request as MiniflareRequest } from "miniflare";
import { FakeMicrosoft, plainMessage } from "../../../mail/src/testing/index.ts";
import { startServer, until, type TestServer } from "./harness.ts";

const ADDRESS = "ana@contoso.example";
const MB = 1024 * 1024;
const MICROSOFT_HOSTS = new Set(["login.microsoftonline.com", "graph.microsoft.com"]);
const microsoft = new FakeMicrosoft();
const account = microsoft.addAccount(ADDRESS, { displayName: "Ana Lima" });
let server: TestServer;
let token = "";
let inboxId = "";

async function web(request: MiniflareRequest): Promise<MiniflareResponse | undefined> {
  const url = new URL(request.url);
  if (!MICROSOFT_HOSTS.has(url.hostname)) return undefined;
  const body = request.method === "GET" ? undefined : await request.text();
  const answer = await microsoft.fetch(url.href, { method: request.method, headers: Object.fromEntries(request.headers), ...(body !== undefined && { body }) });
  const bytes = await answer.arrayBuffer();
  return new MiniflareResponse(bytes.byteLength ? bytes : null, { status: answer.status, headers: Object.fromEntries(answer.headers) });
}

before(async () => {
  server = await startServer({ web });
  token = (await server.pair()).token;
});
after(async () => {
  await server?.stop();
});

const call = (method: string, path: string, body?: unknown) => server.call(method, path, body, token);
const found = async (words: string) => (await call("GET", `/v1/search?q=${encodeURIComponent(words)}`)).body.items as any[];
const folderOf = (subject: string) => account.mailbox.folder(account.mailbox.all().find((m) => m.email.subject === subject)!.folder).name;

test("says it can connect Outlook, and does by signing in with Microsoft", async () => {
  const info = (await call("GET", "/v1/info")).body;
  assert.deepEqual([info.providers.includes("outlook"), info.providers.includes("imap"), info.microsoftSignIn], [true, false, { available: false }]);
  for (let i = 1; i <= 3; i++) await account.deliver(plainMessage({ from: "Bo <bo@people.example>", to: ADDRESS, subject: `Note ${i}`, body: `Small note number ${i}.` }).raw);
  const started = await call("POST", "/v1/microsoft/sign-ins", { client: { clientId: microsoft.clientId }, name: "Contoso", color: "#277A40" });
  assert.equal(started.status, 200, JSON.stringify(started.body));
  const back = await microsoft.fetch(started.body.url, { method: "GET" });
  const outcome = await call("POST", `/v1/microsoft/sign-ins/${started.body.id}/finish`, { callback: back.headers.get("location") });
  assert.equal(outcome.body.state, "connected", JSON.stringify(outcome.body));
  inboxId = outcome.body.inboxId;
  await until("the first sync", async () => (await found("note")).length === 3);
  const [inbox] = (await call("GET", "/v1/inboxes")).body;
  assert.deepEqual([inbox.address, inbox.provider, inbox.status], [ADDRESS, "outlook", "ok"]);
});

test("a mail over 2 MiB arrives without its file's bytes in memory, and the file still opens", async () => {
  const bytes = randomBytes(5 * MB);
  const lines = [
    "From: Bo <bo@people.example>", `To: ${ADDRESS}`, "Subject: The floor plan", `Date: ${new Date().toUTCString()}`, "Message-ID: <plan@people.example>", "MIME-Version: 1.0",
    'Content-Type: multipart/mixed; boundary="parts"', "", "--parts", "Content-Type: text/plain; charset=utf-8", "", "The plan is attached.",
    "--parts", 'Content-Type: application/pdf; name="plan.pdf"', 'Content-Disposition: attachment; filename="plan.pdf"', "Content-Transfer-Encoding: base64", "",
  ];
  await account.deliver(`${lines.join("\r\n")}\r\n${bytes.toString("base64").replace(/.{76}/g, "$&\r\n")}\r\n--parts--\r\n`);
  await call("POST", `/v1/inboxes/${inboxId}/sync`);
  await until("the large mail", async () => (await found("floor plan")).length === 1);
  const detail = (await call("GET", `/v1/threads/${(await found("floor plan"))[0].id}`)).body;
  const [message] = detail.messages;
  assert.match(message.text, /The plan is attached/);
  const [file] = message.attachments;
  assert.deepEqual([file.filename, file.mimeType], ["plan.pdf", "application/pdf"]);
  const answer = await server.mf.dispatchFetch(`https://mail.example/v1/messages/${message.id}/attachments/${file.id}`, { headers: { authorization: `Bearer ${token}` } });
  assert.equal(answer.status, 200);
  assert.ok(Buffer.from(await answer.arrayBuffer()).equals(bytes), "the same bytes");
});

test("done goes to the Archive and back, and a reset of the object signs in with the newest token", async () => {
  const [note] = await found("Note 2");
  const done = await call("POST", "/v1/actions", { threadIds: [note.id], action: { kind: "done" } });
  await until("the move to the Archive", async () => folderOf("Note 2") === "Archive");
  await call("POST", `/v1/actions/${done.body.records[0].id}/undo`);
  await until("the move back", async () => folderOf("Note 2") === "Inbox");

  const given = account.tokens.given.length;
  assert.ok(given >= 2, "Microsoft gave a newer one than the sign-in's");
  await server.evict();
  await account.deliver(plainMessage({ from: "Bo <bo@people.example>", to: ADDRESS, subject: "After the restart", body: "Still here." }).raw);
  await call("POST", `/v1/inboxes/${inboxId}/sync`);
  await until("mail after the reset", async () => (await found("After the restart")).length === 1);
  assert.ok(account.tokens.given.length > given, "signed in again, with the token kept");
  assert.equal((await call("GET", "/v1/inboxes")).body[0].status, "ok");
  // Neither a token nor the code is in a log line.
  const secrets = [...account.tokens.given, "code-secret-"];
  assert.deepEqual(server.logs.filter((line) => secrets.some((secret) => line.includes(secret))), []);
  assert.deepEqual(server.outside, [], "nothing else was asked for");
});
