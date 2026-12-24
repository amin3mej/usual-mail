// Agents with limits a person can see (docs/contract-agents.md): what each may do, on Devices and agents and on its own
// page, changing it, what it read and did, removing it, and the address to give an assistant that signs in.
import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { AGENT_LEVEL_WORDS, ServiceError, type AgentLogEntry } from "@usualmail/core";
import { CLAUDE } from "./fake-agents.ts";
import type { FakeService } from "./fake-service.ts";
import { hiddenValue, setup, textOf } from "./helpers.ts";

/** Claude Code reads and drafts in Northwind, reads Harbor, and signed in from claude.ai. */
function limited(fake: FakeService) {
  Object.assign(fake.devices.find((device) => device.id === "dev_agent_1")!, { app: CLAUDE.id, levels: { inb_northwind: "draft", inb_harbor: "read" } });
}
const inbox = (fake: FakeService, id: string) => fake.inboxes.find((item) => item.id === id)!;
/** The choice each inbox's row has picked. */
const picked = (body: string) => Object.fromEntries([...body.matchAll(/name="level-(\w+)" value="(\w+)" checked/g)].map((m) => [m[1]!, m[2]!]));

describe("Devices and agents, the agents", () => {
  test("each says what it may do in each of its inboxes, where it signed in from, and leads to its own page", async () => {
    const app = setup();
    limited(app.fake);
    const { body } = await app.page("/devices");
    const text = textOf(body);
    assert.match(text, /Claude Code Signed in from claude\.ai · connected 2 Oct 2026, 08:30 UTC · last seen 16 Nov 2026, 09:01 UTC Northwind Studio Read and draft Harbor & Pine Read /);
    assert.match(text, /Hermes Agent · paired 1 Nov 2026, 12:00 UTC Personal Read, draft and act /, "one from before levels may act");
    assert.match(body, /<a class="button" href="\/devices\/dev_agent_1">/);
    assert.match(text, /To use it again, connect it again from the assistant\./);
    assert.match(text, /To use this agent again, pair it with a new code\./);
  });

  test("an inbox closed to agents is left out of what it may do, and one that sees nothing says so", async () => {
    const app = setup();
    inbox(app.fake, "inb_personal").agentAccess = false;
    const text = textOf((await app.page("/devices")).body);
    assert.match(text, /Hermes Agent · paired [^·]+ It sees no inbox\. Agent access is off for Personal, so it can't read that inbox yet\./);
  });

  test("the form for a code offers every level, each with what it means, and picks none", async () => {
    const { body } = await setup().page("/devices");
    assert.deepEqual(picked(body), { inb_northwind: "none", inb_harbor: "none", inb_personal: "none" });
    for (const { name, explain } of Object.values(AGENT_LEVEL_WORDS)) assert.ok(textOf(body).includes(`${name}: ${explain}`), name);
    assert.deepEqual([...body.matchAll(/name="level-inb_harbor" value="(\w+)"/g)].map((m) => m[1]), ["none", "read", "draft", "act"]);
  });
});

describe("the address to give an assistant", () => {
  test("a public one is for any assistant, with the command for Claude Code", async () => {
    const { body } = await setup().page("/devices");
    assert.match(body, /data-copy="https:\/\/mail\.example\.org\/mcp"/);
    assert.match(body, /data-copy="claude mcp add --transport http usual-mail https:\/\/mail\.example\.org\/mcp"/);
    assert.match(textOf(body), /in Claude as a custom connector, in ChatGPT as a custom MCP server/);
  });

  test("this computer's own is only for an app here, and the page says what Claude and ChatGPT need", async () => {
    const app = setup();
    app.fake.agents.connect = "http://localhost:8484/mcp";
    const { body } = await app.page("/devices");
    assert.match(textOf(body), /they need your server at a public https address/);
    assert.match(textOf(body), /In Claude Code on this computer, run this/);
    assert.match(body, /data-copy="claude mcp add --transport http usual-mail http:\/\/localhost:8484\/mcp"/);
    assert.doesNotMatch(body, /data-copy="http:\/\/localhost:8484\/mcp"/, "nothing to type into an assistant that comes from elsewhere");
  });

  test("without one it says what it takes, and offers no command", async () => {
    const app = setup();
    app.fake.agents.connect = undefined;
    const { body } = await app.page("/devices");
    assert.match(textOf(body), /they need your server at a public https address/);
    assert.match(textOf(body), /open this page on that computer/);
    assert.doesNotMatch(body, /claude mcp add/);
  });
});

describe("an agent's own page: what it may do", () => {
  test("starts from what it may do now: an inbox closed to agents is at nothing, whatever it was given", async () => {
    const app = setup();
    limited(app.fake);
    inbox(app.fake, "inb_harbor").agentAccess = false;
    const { status, body } = await app.page("/devices/dev_agent_1");
    assert.equal(status, 200);
    assert.deepEqual(picked(body), { inb_northwind: "draft", inb_harbor: "none", inb_personal: "none" });
    assert.match(textOf(body), /Harbor & Pine \(closed to agents; a choice here opens it for this one only\)/);
    assert.match(body, /<h1>Claude Code<\/h1>/);
    assert.match(textOf(body), /Signed in from claude\.ai · connected 2 Oct 2026/);
  });

  test("one from before levels may act in each of its inboxes", async () => {
    assert.deepEqual(picked((await setup().page("/devices/dev_agent_1")).body), { inb_northwind: "act", inb_harbor: "act", inb_personal: "none" });
  });

  test("saving sends the whole map, without the inboxes at nothing, and comes back", async () => {
    const app = setup();
    const res = await app.post("/devices/dev_agent_1/access", { "level-inb_northwind": "read", "level-inb_harbor": "none", "level-inb_personal": "draft", "level-inb_unknown": "act" });
    assert.equal(res.status, 303);
    assert.equal(res.headers.get("location"), "/devices/dev_agent_1?done=access-saved");
    assert.deepEqual(app.fake.callsTo("updateDevice").map((args) => args.slice(1)), [["dev_agent_1", { levels: { inb_northwind: "read", inb_personal: "draft" } }]]);
    const { body } = await app.page("/devices/dev_agent_1?done=access-saved");
    assert.match(textOf(body), /Saved\. It holds from the agent's next request on\./);
    assert.deepEqual(picked(body), { inb_northwind: "read", inb_harbor: "none", inb_personal: "draft" });
  });

  test("nothing anywhere leaves it connected, seeing nothing", async () => {
    const app = setup();
    await app.post("/devices/dev_agent_1/access", { "level-inb_northwind": "none", "level-inb_harbor": "none", "level-inb_personal": "none" });
    assert.deepEqual(app.fake.callsTo("updateDevice").map((args) => args[2]), [{ levels: {} }]);
  });

  test("a change the server refuses shows why, with the choices as they were made", async () => {
    const app = setup();
    app.fake.failNext("updateDevice", new ServiceError("conflict", "Not now"));
    const res = await app.post("/devices/dev_agent_1/access", { "level-inb_personal": "draft" });
    assert.equal(res.status, 409);
    const body = await res.text();
    assert.match(body, /Not now/);
    assert.deepEqual(picked(body), { inb_northwind: "none", inb_harbor: "none", inb_personal: "draft" });
  });
});

describe("an agent's own page: what it read and did", () => {
  test("each line says what, in which inbox and when, the newest first", async () => {
    const { body } = await setup().page("/devices/dev_agent_1");
    const lines = [...body.matchAll(/<li class="log-line">(.*?)<\/li>/gs)].map((m) => textOf(m[1]!).trim());
    assert.deepEqual(lines, [
      "Looked at Home: 5 mails Across its inboxes 16 Nov 2026, 09:01 UTC",
      "Wrote a draft, “Re: Renewal terms for next year” Northwind Studio 16 Nov 2026, 08:56 UTC",
      "Opened “Renewal terms for next year”, 2 times Northwind Studio 16 Nov 2026, 08:55 UTC",
      "Searched for “deposit”: nothing found Harbor & Pine 16 Nov 2026, 08:54 UTC",
      "Asked to mark 3 mails done Harbor & Pine 15 Nov 2026, 17:20 UTC",
      "Put 2 mails in receipts Northwind Studio 15 Nov 2026, 17:19 UTC",
      "Listened for new mail and changes Across its inboxes 15 Nov 2026, 17:18 UTC",
    ]);
    assert.doesNotMatch(body, /class="pager"/, "one page holds it all");
  });

  test("fifty at a time, with the way to older ones and back to the newest", async () => {
    const app = setup();
    const entry = (n: number): AgentLogEntry => ({ id: `log_${n}`, at: "2026-11-16T09:00:00Z", kind: "searched", words: `word ${n}`, count: 1 });
    app.fake.agents.logs.set("dev_agent_1", Array.from({ length: 60 }, (_, n) => entry(n + 1)));
    const first = (await app.page("/devices/dev_agent_1")).body;
    assert.equal(first.match(/class="log-line"/g)?.length, 50);
    assert.match(first, /<nav class="pager" aria-label="Pages"><a class="button" href="\/devices\/dev_agent_1\?cursor=50">Older<\/a><\/nav>/);
    const second = (await app.page("/devices/dev_agent_1?cursor=50")).body;
    assert.match(textOf(second), /word 51/);
    assert.equal(second.match(/class="log-line"/g)?.length, 10);
    assert.match(second, /<nav class="pager" aria-label="Pages"><a class="button" href="\/devices\/dev_agent_1">Newest<\/a><\/nav>/);
    assert.deepEqual(app.fake.callsTo("agentLog").map((args) => args[2]), [{ limit: 50 }, { limit: 50, cursor: "50" }]);
  });

  test("one that did nothing yet says so", async () => {
    assert.match(textOf((await setup().page("/devices/dev_agent_2")).body), /What it read and did [^"]+ Nothing yet\./);
  });

  test("a person's own device, and one nobody knows, have no such page", async () => {
    const app = setup();
    for (const id of ["dev_mac_1", "dev_unknown"]) {
      assert.equal((await app.get(`/devices/${id}`)).status, 404, id);
      assert.equal((await app.post(`/devices/${id}/access`, { "level-inb_northwind": "read" })).status, 404, `${id}, changed`);
    }
  });
});

describe("removing an agent", () => {
  test("from its own page comes back to it, which then only shows what it read and did", async () => {
    const app = setup();
    const before = (await app.page("/devices/dev_agent_1")).body;
    assert.equal(hiddenValue(before, "return"), "/devices/dev_agent_1");
    const res = await app.post("/devices/dev_agent_1/revoke", { return: "/devices/dev_agent_1" });
    assert.equal(res.headers.get("location"), "/devices/dev_agent_1?done=revoked");
    const { status, body } = await app.page("/devices/dev_agent_1?done=revoked");
    assert.equal(status, 200);
    assert.match(body, /<h1>An agent you removed<\/h1>/);
    assert.match(textOf(body), /Looked at Home: 5 mails/);
    assert.deepEqual(picked(body), {}, "nothing to change any more");
    assert.doesNotMatch(body, /\/revoke"/);
  });

  test("from the list goes back to the list, and never to another site", async () => {
    for (const fields of [{}, { return: "//evil.example/" }, { return: "https://evil.example/" }] as Array<Record<string, string>>) {
      const res = await setup().post("/devices/dev_agent_2/revoke", fields);
      assert.equal(res.headers.get("location"), "/devices?done=revoked");
    }
  });
});
