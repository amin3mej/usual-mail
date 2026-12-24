// A rule and the mail an inbox already holds, in workerd (docs/contract-rules.md): hundreds of threads matched, sorted
// by two actions and put back by one call each within a Durable Object's limits on a statement, and mail that joins a
// sorted thread put away again.

import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import { plainMessage } from "../../../mail/src/testing/index.ts";
import { ADDRESS, connectGmail, startServer, until, type TestServer } from "./harness.ts";

const COUNT = 230;
const SHOP = "deals@fernhill.example";
const OFFER = { from: `Fernhill Deals <${SHOP}>`, to: ADDRESS, body: "Two for one." };

let server: TestServer;
let token = "";
let inboxId = "";

const inGmailsInbox = () => [...server.fake.mailbox.messages.values()].filter((message) => message.labelIds.has("INBOX")).length;
const matches = async () => (await server.call("GET", `/v1/inboxes/${inboxId}/rules/matches?from=${encodeURIComponent(SHOP)}`, undefined, token)).body;

before(async () => {
  server = await startServer();
  token = (await server.pair()).token;
  for (let i = 0; i < COUNT; i++) await server.fake.deliver(plainMessage({ ...OFFER, subject: `Offer ${i}` }).raw);
  inboxId = (await connectGmail(server, token)).id;
  await until("the first sync", async () => (await matches()).threads === COUNT, 60_000);
});

after(async () => {
  await server?.stop();
});

test("a rule sorts hundreds of threads already here, once, and one undo puts them all back", async () => {
  assert.equal((await matches()).newest.length, 3);
  const rule = await server.call("POST", `/v1/inboxes/${inboxId}/rules`, {
    text: "Offers from Fernhill are newsletters, archived", match: { from: SHOP }, then: [{ kind: "categorize", category: "newsletter" }, { kind: "done" }],
  }, token);
  assert.equal(rule.status, 200, JSON.stringify(rule.body));
  const answer = await server.call("POST", `/v1/rules/${rule.body.id}/apply`, { all: true }, token);
  assert.deepEqual([answer.status, answer.body.changed, answer.body.rule?.hits], [200, COUNT, COUNT], JSON.stringify(answer.body));
  await until("Gmail to have archived them", () => inGmailsInbox() === 0, 60_000);

  const again = await server.call("POST", `/v1/rules/${rule.body.id}/apply`, { all: true }, token);
  assert.deepEqual([again.body.changed, again.body.batch], [0, undefined], "they are sorted");

  const undone = await server.call("POST", "/v1/actions/undo", { batch: answer.body.batch }, token);
  assert.deepEqual([undone.status, undone.body], [200, { undone: 2 * COUNT, left: [] }], "two records a thread");
  await until("Gmail to have them back", () => inGmailsInbox() === COUNT, 60_000);
  assert.deepEqual(await server.sql("SELECT DISTINCT category, categorized_by, done FROM threads"), [{ category: "unknown", categorized_by: null, done: 0 }]);
});
