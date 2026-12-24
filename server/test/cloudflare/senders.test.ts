// One sender's mail as a whole in workerd (docs/contract-senders.md): hundreds of threads changed by one call within a
// Durable Object's limits on a statement, other calls answered in between, and the work going on to its end when the app
// that asked is gone.

import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import { plainMessage } from "../../../mail/src/testing/index.ts";
import { ADDRESS, BASE, connectGmail, startServer, until, type TestServer } from "./harness.ts";

const COUNT = 330;
const SHOP = "deals@fernhill.example";

let server: TestServer;
let token = "";
let query = "";
let ref: { inboxId: string; address: string };

const mail = async () => (await server.call("GET", `/v1/senders/mail?${query}`, undefined, token)).body;
/** How many of the shop's messages Gmail keeps in its inbox: all there but Ann's. */
const inGmailsInbox = () => [...server.fake.mailbox.messages.values()].filter((message) => message.labelIds.has("INBOX")).length - 1;

before(async () => {
  server = await startServer();
  token = (await server.pair()).token;
  for (let i = 0; i < COUNT; i++) {
    await server.fake.deliver(plainMessage({ from: `Fernhill Deals <${SHOP}>`, to: ADDRESS, subject: `Offer ${i}`, body: "Two for one." }).raw);
  }
  await server.fake.deliver(plainMessage({ from: "Ann <ann@people.example>", to: ADDRESS, subject: "Lunch", body: "Thursday?" }).raw);
  const inbox = await connectGmail(server, token);
  ref = { inboxId: inbox.id, address: SHOP };
  query = new URLSearchParams(ref).toString();
  await until("the first sync", async () => (await mail()).threads === COUNT, 60_000);
});

after(async () => {
  await server?.stop();
});

test("one call marks hundreds of threads done, and other calls are answered while it runs", async () => {
  let ended = false;
  const work = server.call("POST", "/v1/senders/actions", { ...ref, action: { kind: "done" } }, token).finally(() => (ended = true));
  const counts = await server.call("GET", "/v1/counts", undefined, token);
  assert.equal(counts.status, 200);
  assert.equal(ended, false, "answered before all of it was done");
  const answer = await work;
  assert.equal(answer.status, 200, JSON.stringify(answer.body));
  assert.deepEqual([answer.body.changed, answer.body.sender.threads, answer.body.sender.open], [COUNT, COUNT, 0]);
  await until("Gmail to have archived them", () => inGmailsInbox() === 0, 60_000);

  const undone = await server.call("POST", "/v1/actions/undo", { batch: answer.body.batch }, token);
  assert.deepEqual([undone.status, undone.body], [200, { undone: COUNT, left: [] }]);
  await until("Gmail to have them back", () => inGmailsInbox() === COUNT, 60_000);
});

test("goes on to the end when the app that asked is gone", async () => {
  const gone = new AbortController();
  const asked = server.mf.dispatchFetch(`${BASE}/v1/senders/actions`, {
    method: "POST",
    headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
    body: JSON.stringify({ ...ref, action: { kind: "trash" } }),
    signal: gone.signal as never,
  });
  const failed = assert.rejects(asked, "the app was gone before the answer");
  // Asked without a pause: all of it takes a fraction of a second.
  for (const end = Date.now() + 20_000; (await mail()).threads === COUNT;) assert.ok(Date.now() < end, "none of them");
  gone.abort();
  await failed;
  await until("all of them", async () => (await mail()).threads === 0, 60_000);
  assert.equal((await server.sql<{ n: number }>("SELECT count(*) AS n FROM threads WHERE trashed = 1"))[0]!.n, COUNT);
  assert.equal((await server.sql<{ n: number }>("SELECT count(DISTINCT batch) AS n FROM actions WHERE kind = 'trash'"))[0]!.n, 1);
});
