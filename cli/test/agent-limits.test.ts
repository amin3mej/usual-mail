// What an agent may do in each inbox, and what it read and did (docs/contract-agents.md): `agent add --level`, `agent access`
// and `agent log`, and a server from before 0.4.0, which has neither.

import assert from "node:assert/strict";
import { after, before, beforeEach, describe, test } from "node:test";
import type { AgentLogEntry, Inbox } from "@usualmail/core";
import { run, savedConfig, scratch, type Options } from "./helpers.ts";
import { StandIn } from "./stand-in.ts";

let home: { dir: string; remove: () => void };
let server: StandIn;
let options: Options;
let acme: Inbox;
let shop: Inbox;
let quiet: Inbox;

before(() => {
  home = scratch();
});
after(async () => {
  await server.close();
  home.remove();
});
beforeEach(async () => {
  await server?.close();
  server = new StandIn();
  await server.listen();
  const me = server.addDevice("person", "usual-mail on test-machine");
  savedConfig(home.dir, { server: server.url, token: me.token, deviceId: me.device.id, deviceName: "usual-mail on test-machine" });
  options = { home: home.dir };
  acme = server.addInbox({ name: "Acme", address: "ana@acme.example", agentAccess: true });
  shop = server.addInbox({ name: "Shop", address: "ana@shop.example", agentAccess: true });
  quiet = server.addInbox({ name: "Quiet", address: "ana@quiet.example", agentAccess: false });
});

const levelsOf = (name: string) => server.devices.find((device) => device.name === name)!.levels;

describe("agent add", () => {
  test("--level is what it may do in the inboxes it is given", async () => {
    const ran = await run(["agent", "add", "Reader", "--inbox", "Acme,Shop", "--level", "read"], options);
    assert.equal(ran.code, 0, ran.stderr);
    assert.deepEqual(levelsOf("Reader"), { [acme.id]: "read", [shop.id]: "read" });
    assert.match(ran.stdout, /Added the agent "Reader"\. It may read in: Acme, Shop\./);
  });

  test("in a terminal it asks, the least first, unless the flag says", async () => {
    const asked = await run(["agent", "add"], { ...options, interactive: true, answers: ["Helper", "1,2", ""] });
    assert.equal(asked.code, 0, asked.stderr);
    assert.deepEqual(asked.questions, ["The agent's name (shown in the device list): ", "Numbers separated by commas, or all: ", "Number [1]: "]);
    assert.match(asked.stdout, /What may it do there\?\n +1 {2}Read: List, search and open the inbox's mail and files\.\n +2 {2}Read and draft: /);
    assert.deepEqual(levelsOf("Helper"), { [acme.id]: "read", [shop.id]: "read" });
    const third = await run(["agent", "add"], { ...options, interactive: true, answers: ["Third", "1", "3"] });
    assert.equal(third.code, 0, third.stderr);
    assert.deepEqual(levelsOf("Third"), { [acme.id]: "act" });
    const said = await run(["agent", "add", "--level", "draft"], { ...options, interactive: true, answers: ["Second", "2"] });
    assert.equal(said.code, 0, said.stderr);
    assert.deepEqual(levelsOf("Second"), { [shop.id]: "draft" });
  });

  test("refuses another word, before anything is made", async () => {
    const ran = await run(["agent", "add", "Reader", "--all", "--level", "write"], options);
    assert.equal(ran.code, 2);
    assert.match(ran.stderr, /--level takes read, draft or act, not "write"\./);
    assert.equal(server.requests.length, 0);
  });
});

describe("agent access", () => {
  test("shows what the agent may do, and changes nothing", async () => {
    server.addDevice("agent", "Helper", [acme.id, quiet.id], { levels: { [acme.id]: "draft", [quiet.id]: "act" } });
    const ran = await run(["agent", "access", "helper"], options);
    assert.equal(ran.code, 0, ran.stderr);
    assert.equal(ran.stdout, "What Helper may do:\nINBOX  MAY\nAcme   read and draft\nShop   nothing\nQuiet  nothing\n");
    assert.equal(server.calls("updateDevice").length, 0);
  });

  test("changes the inboxes it is told and leaves the others", async () => {
    const { device } = server.addDevice("agent", "Helper", [acme.id, shop.id], { levels: { [acme.id]: "act", [shop.id]: "act" } });
    const ran = await run(["agent", "access", device.id, "--inbox", "ana@acme.example", "--level", "read"], options);
    assert.equal(ran.code, 0, ran.stderr);
    assert.deepEqual(levelsOf("Helper"), { [acme.id]: "read", [shop.id]: "act" });
    assert.match(ran.stdout, /^What Helper may do now:\nINBOX {2}MAY\nAcme {3}read\nShop {3}read, draft and act\nQuiet {2}nothing\n$/);

    const taken = await run(["agent", "access", "Helper", "--inbox", "Shop", "--level", "none", "--json"], options);
    assert.deepEqual(JSON.parse(taken.stdout).levels, { [acme.id]: "read" });
    const all = await run(["agent", "access", "Helper", "--all", "--level", "none"], options);
    assert.equal(all.code, 0, all.stderr);
    assert.deepEqual(levelsOf("Helper"), {});
  });

  test("opens a closed inbox only when it is chosen, for this agent alone", async () => {
    server.addDevice("agent", "Other", [quiet.id], { levels: { [quiet.id]: "act" } });
    // It was given the closed inbox before: a change elsewhere must not let it in.
    server.addDevice("agent", "Helper", [acme.id, quiet.id], { levels: { [acme.id]: "act", [quiet.id]: "act" } });
    const elsewhere = await run(["agent", "access", "Helper", "--inbox", "Acme", "--level", "read"], options);
    assert.deepEqual(levelsOf("Helper"), { [acme.id]: "read" });
    assert.equal(quiet.agentAccess, false);
    assert.doesNotMatch(elsewhere.stdout, /Turned on/);

    const chosen = await run(["agent", "access", "Helper", "--inbox", "Quiet", "--level", "draft"], options);
    assert.match(chosen.stdout, /^Turned on agent access for: Quiet\. No other agent sees it\.\nWhat Helper may do now:/);
    assert.match(chosen.stdout, /Quiet {2}read and draft/);
    assert.equal(quiet.agentAccess, true);
    assert.deepEqual(server.devices.find((device) => device.name === "Other")!.inboxIds, []);
  });

  test("an agent from before there were levels may act where it is", async () => {
    server.addDevice("agent", "Old one", [acme.id, shop.id]);
    await run(["agent", "access", "Old one", "--inbox", "Shop", "--level", "read"], options);
    assert.deepEqual(levelsOf("Old one"), { [acme.id]: "act", [shop.id]: "read" });
  });

  test("a level without an inbox, an inbox without a level, another word and a missing agent are refused", async () => {
    server.addDevice("agent", "Helper", [acme.id]);
    const cases: Array<[string[], RegExp, number]> = [
      [["Helper", "--level", "read"], /pass --level and the inboxes: --inbox, or --all/, 2],
      [["Helper", "--inbox", "Acme"], /pass --level and the inboxes/, 2],
      [["Helper", "--all"], /pass --level and the inboxes/, 2],
      [["Helper", "--all", "--level", "all"], /--level takes read, draft, act or none, not "all"\./, 2],
      [[], /needs the agent: its id or name/, 2],
      [["Nobody", "--all", "--level", "read"], /No agent is called "Nobody"/, 1],
      [["usual-mail on test-machine", "--all", "--level", "read"], /No agent is called/, 1],
      [["Helper", "--inbox", "Nowhere", "--level", "read"], /No inbox is called "Nowhere"/, 1],
    ];
    for (const [argv, words, code] of cases) {
      const ran = await run(["agent", "access", ...argv], options);
      assert.equal(ran.code, code, argv.join(" "));
      assert.match(ran.stderr, words, argv.join(" "));
    }
    assert.equal(server.calls("updateDevice").length, 0);
  });
});

describe("agent log", () => {
  const entry = (n: number, more: Partial<AgentLogEntry> = {}): AgentLogEntry =>
    ({ id: `log_${n}`, at: "2026-11-16T09:30:00Z", kind: "searched", words: `word ${n}`, count: n, ...more });

  test("shows each line's time, inbox and words", async () => {
    const { device } = server.addDevice("agent", "Helper", [acme.id]);
    server.agentLogs.set(device.id, [
      entry(3),
      entry(1, { kind: "opened", inboxId: acme.id, threadId: "thr_1", subject: "Quarterly plan", words: undefined }),
      entry(0, { kind: "searched", inboxId: "inb_gone", words: "invoice" }),
    ]);
    const ran = await run(["agent", "log", "Helper"], options);
    assert.equal(ran.code, 0, ran.stderr);
    assert.deepEqual(ran.stdout.split("\n"), [
      "WHEN                  INBOX     WHAT",
      "2026-11-16 09:30 UTC  several   Searched for “word 3”: 3 mails",
      "2026-11-16 09:30 UTC  Acme      Opened “Quarterly plan”",
      "2026-11-16 09:30 UTC  inb_gone  Searched for “invoice”: nothing found",
      "",
    ]);
    const json = await run(["agent", "log", "Helper", "--json"], options);
    assert.deepEqual(JSON.parse(json.stdout), JSON.parse(JSON.stringify(server.agentLogs.get(device.id))));
  });

  test("a subject can't reach the terminal's controls", async () => {
    const { device } = server.addDevice("agent", "Helper", [acme.id]);
    server.agentLogs.set(device.id, [entry(1, { kind: "opened", inboxId: acme.id, threadId: "thr_1", subject: "Hi\u001b[2J\u009b31m\r\nWHEN", words: undefined })]);
    const { stdout } = await run(["agent", "log", "Helper"], options);
    assert.doesNotMatch(stdout.replaceAll("\n", ""), /\p{Cc}/u);
    assert.equal(stdout.split("\n").length, 3, "one line, whatever the subject holds");
  });

  test("goes on over the pages to --limit, and says when there is more", async () => {
    const { device } = server.addDevice("agent", "Helper", [acme.id]);
    server.agentLogs.set(device.id, Array.from({ length: 450 }, (_, n) => entry(n)));
    const lines = async (...argv: string[]) => (await run(["agent", "log", "Helper", ...argv], options)).stdout.trimEnd().split("\n");
    const first = await lines();
    assert.equal(first.length, 52);
    assert.equal(first.at(-1), "There is more: `--limit 100` shows older lines too.");
    server.requests.length = 0;
    const most = await lines("--limit", "430");
    assert.equal(most.length, 432);
    assert.match(most[430]!, /word 429/);
    assert.equal(server.calls("agentLog").length, 3);
    const all = await lines("--limit", "450");
    assert.equal(all.length, 451, "nothing is left, so nothing is said about it");
  });

  test("one that was removed is found by its id; nothing yet, and an unknown one, are said", async () => {
    const { device } = server.addDevice("agent", "Helper", [acme.id]);
    assert.equal((await run(["agent", "log", "Helper"], options)).stdout, "It has read and done nothing yet.\n");
    server.agentLogs.set(device.id, [entry(3)]);
    assert.equal((await run(["agent", "remove", "Helper", "--keep-access"], options)).code, 0);
    assert.match((await run(["agent", "log", device.id], options)).stdout, /word 3/);
    const byName = await run(["agent", "log", "Helper"], options);
    assert.deepEqual([byName.code, /No agent is called "Helper"/.test(byName.stderr)], [1, true]);
    const unknown = await run(["agent", "log", "dev_999"], options);
    assert.equal(unknown.code, 1);
    assert.match(unknown.stderr, /No such agent\. `usual-mail agent list` shows what there is\./);
  });

  test("--limit takes a whole number above 0, and the agent is needed", async () => {
    for (const limit of ["0", "-1", "2.5", "many"]) {
      const ran = await run(["agent", "log", "Helper", `--limit=${limit}`], options);
      assert.equal(ran.code, 2, limit);
      assert.match(ran.stderr, /--limit takes a whole number above 0\./);
    }
    assert.equal((await run(["agent", "log"], options)).code, 2);
    assert.equal(server.requests.length, 0);
  });
});

describe("a server from before 0.4.0", () => {
  beforeEach(() => {
    server.agents = undefined;
  });

  test("add works as it did, and opens the inbox by its own switch", async () => {
    const ran = await run(["agent", "add", "Helper", "--inbox", "Quiet"], options);
    assert.equal(ran.code, 0, ran.stderr);
    assert.deepEqual(server.calls("createPairingCode")[0]!.body, { kind: "agent", inboxIds: [quiet.id] });
    assert.deepEqual(server.calls("updateInbox").map((request) => [request.path, request.body]), [[`/v1/inboxes/${quiet.id}`, { agentAccess: true }]]);
    assert.equal(server.calls("updateDevice").length, 0);
    assert.match(ran.stdout, /Turned on agent access for: Quiet\./);
    const asked = await run(["agent", "add"], { ...options, interactive: true, answers: ["Second", "1"] });
    assert.equal(asked.code, 0, "no level is asked: " + asked.stderr);
  });

  test("a level, access and the log say what to do first; removing says nothing about a log", async () => {
    server.addDevice("agent", "Helper", [acme.id]);
    const words = /This server is older than 0\.4\.0: an agent may do everything in an inbox it was given.*Update the server first\./;
    for (const argv of [["add", "Reader", "--all", "--level", "read"], ["access", "Helper", "--all", "--level", "read"], ["log", "Helper"]]) {
      const ran = await run(["agent", ...argv], options);
      assert.equal(ran.code, 1, argv.join(" "));
      assert.match(ran.stderr, words, argv.join(" "));
    }
    assert.equal(server.calls("createPairingCode").length + server.calls("updateDevice").length, 0);
    const shown = await run(["agent", "access", "Helper"], options);
    assert.match(shown.stdout, /Acme {3}read, draft and act/);
    assert.doesNotMatch((await run(["agent", "remove", "Helper", "--keep-access"], options)).stdout, /agent log/);
  });
});
