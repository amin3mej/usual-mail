// What an agent may do in each inbox (docs/contract-agents.md, "What it may do in each inbox"; src/service/agents.ts):
// every route it may call that changes something, at each level; giving levels with a pairing code; changing them; and
// the inbox's own switch, which stays above them.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { AGENT_LEVELS, ROUTES, ServiceError, type AgentLevel, type AgentLevels, type Caller, type Device, type Inbox, type RouteName, type Thread } from "@usualmail/core";
import { eq } from "drizzle-orm";
import { devices } from "../src/db/index.ts";
import { createApp } from "../src/rest/app.ts";
import { levelIn } from "../src/service/access.ts";
import { historyFromKnown, HOUR, KNOWN, listen, makeServer, type TestServer } from "./helpers.ts";

let t: TestServer;
let box: Inbox;
let app: ReturnType<typeof createApp>;
beforeEach(async () => {
  t = await makeServer();
  app = createApp(t.server, { log: t.host.log, scheduler: t.clock });
  box = (await t.connect({ address: "me@levels.example", name: "Levels", history: [historyFromKnown], agentAccess: true })).inbox;
});
afterEach(() => t.close());

const refuses = (code: string, words: RegExp) => (error: unknown) => error instanceof ServiceError && error.code === code && words.test(error.message);

/** An agent paired with a code that names these levels. */
async function agentWith(levels: AgentLevels, name = "Helper"): Promise<{ caller: Caller; token: string; id: string }> {
  const code = await t.server.createPairingCode(t.person, { kind: "agent", inboxIds: Object.keys(levels), levels });
  const { token } = await t.server.pair({ code: code.code, name });
  const caller = (await t.server.authenticate(token))!;
  return { caller, token, id: (caller.actor as { agentId: string }).agentId };
}
const callerNow = async (token: string): Promise<Caller> => (await t.server.authenticate(token))!;
const device = async (id: string): Promise<Device> => (await t.server.listDevices(t.person)).find((one) => one.id === id)!;
let mails = 0;
const newMail = (inbox = box): Promise<Thread> => t.receive(inbox, { from: KNOWN, subject: `Mail ${++mails}`, text: "Hello" });

describe("each level", () => {
  type Ask = { path: string; body?: unknown; raw?: string };
  /** An agent that may act, for what the one tried finds there: a draft an agent wrote, a rule it suggested. */
  let other: Caller;
  beforeEach(async () => {
    other = (await agentWith({ [box.id]: "act" }, "Other")).caller;
  });
  const agentsDraft = () => t.server.saveDraft(other, { inboxId: box.id, to: [KNOWN], subject: "By an agent", body: "Hi" });
  const agentsRule = () => t.server.createRule(other, { inboxId: box.id, text: "Read", match: { from: KNOWN.email }, then: [{ kind: "read" }] });
  const done = async () => t.server.act(other, { threadIds: [(await newMail()).id, (await newMail()).id], action: { kind: "done" } });

  /** Every route an agent may call that changes something: what it needs, and a request that is fine but for the level. */
  const CHANGES: Partial<Record<RouteName, { needs: AgentLevel; ask: () => Promise<Ask> }>> = {
    revokeDevice: { needs: "read", ask: async () => ({ path: "/v1/devices/ITSELF" }) },
    syncInbox: { needs: "read", ask: async () => ({ path: `/v1/inboxes/${box.id}/sync` }) },
    saveDraft: { needs: "draft", ask: async () => ({ path: "/v1/drafts", body: { inboxId: box.id, to: [KNOWN], subject: "Hello", body: "Hi" } }) },
    deleteDraft: { needs: "draft", ask: async () => ({ path: `/v1/drafts/${(await agentsDraft()).id}` }) },
    addDraftFile: { needs: "draft", ask: async () => ({ path: `/v1/drafts/${(await agentsDraft()).id}/files?name=a.txt`, raw: "hello" }) },
    removeDraftFile: {
      needs: "draft",
      ask: async () => {
        const draft = await t.server.addDraftFile(other, (await agentsDraft()).id, { filename: "a.txt", mimeType: "text/plain", content: new TextEncoder().encode("hi") });
        return { path: `/v1/drafts/${draft.id}/files/${draft.files![0]!.id}` };
      },
    },
    updateInbox: { needs: "act", ask: async () => ({ path: `/v1/inboxes/${box.id}`, body: { guide: "Dana first." } }) },
    act: { needs: "act", ask: async () => ({ path: "/v1/actions", body: { threadIds: [(await newMail()).id], action: { kind: "done" } } }) },
    undo: { needs: "act", ask: async () => ({ path: `/v1/actions/${(await done()).records[0]!.id}/undo` }) },
    undoBatch: { needs: "act", ask: async () => ({ path: "/v1/actions/undo", body: { batch: (await done()).records[0]!.batch } }) },
    decide: { needs: "act", ask: async () => ({ path: "/v1/triage/decisions", body: { decisions: [{ threadId: (await newMail()).id, category: "conversation", reason: "A person wrote it" }] } }) },
    createRule: { needs: "act", ask: async () => ({ path: `/v1/inboxes/${box.id}/rules`, body: { text: "Read", match: { from: KNOWN.email }, then: [{ kind: "read" }] } }) },
    updateRule: { needs: "act", ask: async () => ({ path: `/v1/rules/${(await agentsRule()).id}`, body: { text: "Read it" } }) },
    deleteRule: { needs: "act", ask: async () => ({ path: `/v1/rules/${(await agentsRule()).id}` }) },
    writeBrief: {
      needs: "act",
      ask: async () => ({
        path: "/v1/briefs",
        body: { from: new Date(t.clock.now() - HOUR).toISOString(), to: new Date(t.clock.now()).toISOString(), sections: [{ inboxId: box.id, summary: "Quiet", highlights: [] }] },
      }),
    },
  };

  test("every route an agent may change something by is here", () => {
    const names = (Object.keys(ROUTES) as RouteName[]).filter((name) => ROUTES[name].method !== "GET" && ROUTES[name].auth === "any");
    assert.deepEqual(names.sort(), Object.keys(CHANGES).sort());
  });

  for (const level of AGENT_LEVELS) {
    test(`${level} may do what it says and is told that a person has to do the rest`, async () => {
      const { token, id } = await agentWith({ [box.id]: level }, "Tried");
      // Last, since it ends the agent.
      const names: RouteName[] = [...(Object.keys(CHANGES) as RouteName[]).filter((name) => name !== "revokeDevice"), "revokeDevice"];
      for (const name of names) {
        const { needs, ask } = CHANGES[name]!;
        const { path, body, raw } = await ask();
        const was = (await t.server.handled(t.person, { includeSilent: true })).items.length;
        const answer = await app.request(path.replace("ITSELF", id), {
          method: ROUTES[name].method,
          headers: { authorization: `Bearer ${token}`, "content-type": raw === undefined ? "application/json" : "text/plain" },
          ...((raw ?? body) !== undefined && { body: raw ?? JSON.stringify(body) }),
        });
        const text = await answer.text();
        if (AGENT_LEVELS.indexOf(level) >= AGENT_LEVELS.indexOf(needs)) {
          assert.ok(answer.status < 300, `${name}: ${answer.status} ${text}`);
          continue;
        }
        assert.equal(answer.status, 403, `${name}: ${text}`);
        const { error } = JSON.parse(text);
        assert.equal(error.code, "needs_person");
        assert.match(error.message, level === "read" ? /^This agent may only read mail in Levels, so a person has to / : /^This agent may only read mail and write drafts in Levels, so a person has to /);
        assert.equal((await t.server.handled(t.person, { includeSilent: true })).items.length, was);
      }
    });
  }

  test("a level is the inbox's own: one that acts in one inbox and reads another", async () => {
    const { inbox: second } = await t.connect({ address: "also@levels.example", name: "Second", history: [historyFromKnown], agentAccess: true });
    const { caller } = await agentWith({ [box.id]: "act", [second.id]: "read" });
    const here = await newMail();
    const there = await newMail(second);
    await t.server.act(caller, { threadIds: [here.id], action: { kind: "done" } });
    await assert.rejects(t.server.act(caller, { threadIds: [there.id], action: { kind: "done" } }), refuses("needs_person", /in Second/));
    const another = await newMail();
    await assert.rejects(t.server.act(caller, { threadIds: [another.id, there.id], action: { kind: "done" } }), refuses("needs_person", /in Second/));
    assert.equal((await t.server.thread(t.person, another.id)).thread.done, false);
    // A draft can't be moved to where it may not write one.
    const draft = await t.server.saveDraft(caller, { inboxId: box.id, to: [KNOWN], subject: "Hello", body: "Hi" });
    await assert.rejects(t.server.saveDraft(caller, { id: draft.id, inboxId: second.id, to: [KNOWN], subject: "Hello", body: "Hi" }), refuses("needs_person", /in Second/));
  });

  test("no level lets it change a draft a person wrote", async () => {
    const mine = await t.server.saveDraft(t.person, { inboxId: box.id, to: [KNOWN], subject: "Mine", body: "Hi" });
    for (const level of ["draft", "act"] as const) {
      const { caller } = await agentWith({ [box.id]: level });
      await assert.rejects(t.server.deleteDraft(caller, mine.id), refuses("needs_person", /a draft a person wrote/));
    }
  });
});

describe("pairing with a code", () => {
  test("one that names no level acts in each of its inboxes, as before 0.4.0, and so does an agent from then", async () => {
    const { caller } = await t.agent([box.id]);
    const { agentId } = caller.actor as { agentId: string };
    assert.deepEqual(caller.levels, { [box.id]: "act" });
    assert.deepEqual((await device(agentId)).levels, { [box.id]: "act" });
    assert.equal((await t.host.db.select().from(devices).where(eq(devices.id, agentId)).get())!.levels, null);
    const { levels: _levels, ...without } = caller;
    assert.deepEqual([levelIn(without, box.id), levelIn(without, "inb_other")], ["act", null]);
  });

  test("one that names some but not all is refused: the rest wouldn't be meant to be at act", async () => {
    const { inbox: second } = await t.connect({ address: "also@levels.example", agentAccess: true });
    const make = (levels: AgentLevels) => t.server.createPairingCode(t.person, { kind: "agent", inboxIds: [box.id, second.id], levels });
    await assert.rejects(make({ [second.id]: "read" }), refuses("invalid", new RegExp(`levels says nothing about ${box.id}\\. Give a level for each inbox`)));
    await assert.rejects(make({}), refuses("invalid", new RegExp(`levels says nothing about ${box.id}, ${second.id}\\.`)));
    const code = await make({ [box.id]: "draft", [second.id]: "read" });
    const caller = await callerNow((await t.server.pair({ code: code.code, name: "Helper" })).token);
    assert.deepEqual(caller.levels, { [box.id]: "draft", [second.id]: "read" });
  });

  test("what makes no sense is refused in words", async () => {
    const make = (input: object) => t.server.createPairingCode(t.person, input as Parameters<typeof t.server.createPairingCode>[1]);
    await assert.rejects(make({ kind: "agent", inboxIds: [box.id], levels: { inb_other: "read" } }), refuses("invalid", /levels names an inbox that isn't in inboxIds: inb_other/));
    await assert.rejects(make({ kind: "agent", inboxIds: [box.id], levels: { [box.id]: "send" } }), refuses("invalid", /A level is read, draft, act/));
    await assert.rejects(make({ kind: "person", levels: { [box.id]: "read" } }), refuses("invalid", /for agents only/));
    await assert.rejects(make({ kind: "agent", inboxIds: [], levels: {} }), refuses("invalid", /at least one inbox/));
  });
});

describe("changing them", () => {
  test("holds from the next request on, whole: an inbox left out is gone", async () => {
    const { inbox: second } = await t.connect({ address: "also@levels.example", agentAccess: true });
    const { token, id } = await agentWith({ [box.id]: "act", [second.id]: "read" });
    const thread = await newMail();
    const changed = await t.server.updateDevice(t.person, id, { levels: { [box.id]: "read" } });
    assert.deepEqual([changed.levels, changed.inboxIds], [{ [box.id]: "read" }, [box.id]]);
    const now = await callerNow(token);
    assert.deepEqual((await t.server.listInboxes(now)).map((inbox) => inbox.id), [box.id]);
    await assert.rejects(t.server.act(now, { threadIds: [thread.id], action: { kind: "done" } }), refuses("needs_person", /may only read mail/));
    await assert.rejects(t.server.listRules(now, second.id), refuses("not_found", /No such inbox/));

    await t.server.updateDevice(t.person, id, { levels: { [box.id]: "act" } });
    await t.server.act(await callerNow(token), { threadIds: [thread.id], action: { kind: "done" } });
  });

  test("to none leaves it connected and blind", async () => {
    const { token, id } = await agentWith({ [box.id]: "act" });
    await newMail();
    assert.deepEqual((await t.server.updateDevice(t.person, id, { levels: {} })).levels, {});
    const now = await callerNow(token);
    assert.deepEqual(await t.server.listInboxes(now), []);
    assert.deepEqual((await t.server.home(now, {})).items, []);
    assert.deepEqual((await t.server.search(now, { q: "Mail" })).items, []);
    assert.deepEqual((await t.server.counts(now)).inboxes, []);
    assert.equal((await t.server.me(now)).name, "Helper");
  });

  test("needs a person, an agent that is there, and inboxes that are", async () => {
    const { caller, id } = await agentWith({ [box.id]: "read" });
    const change = (who: Caller, which: string, levels: AgentLevels) => t.server.updateDevice(who, which, { levels });
    await assert.rejects(change(caller, id, { [box.id]: "act" }), refuses("needs_person", /Only a person can change what an agent may do/));
    await assert.rejects(change(t.person, "dev_none", {}), refuses("not_found", /No such device/));
    await assert.rejects(change(t.person, (t.person.actor as { deviceId: string }).deviceId, {}), refuses("invalid", /Only an agent has levels/));
    await assert.rejects(change(t.person, id, { inb_none: "read" }), refuses("invalid", /No such inbox: inb_none/));
    await assert.rejects(change(t.person, id, { [box.id]: "send" as AgentLevel }), refuses("invalid", /A level is read, draft, act/));
    const many = Object.fromEntries(Array.from({ length: 101 }, (_, n) => [`inb_${n}`, "read" as const]));
    await assert.rejects(change(t.person, id, many), refuses("invalid", /At most 100 inboxes/));
    assert.deepEqual((await device(id)).levels, { [box.id]: "read" });
    await t.server.revokeDevice(t.person, id);
    await assert.rejects(change(t.person, id, { [box.id]: "act" }), refuses("not_found", /No such device/));
  });

  test("reaches an agent that is listening at once, and a removed one hears no more", async () => {
    const { caller, id } = await agentWith({ [box.id]: "act" });
    const heard = listen(t, caller);
    const first = await newMail();
    await t.server.updateDevice(t.person, id, { levels: {} });
    const second = await newMail();
    await t.server.updateDevice(t.person, id, { levels: { [box.id]: "read" } });
    const third = await newMail();
    await t.server.revokeDevice(t.person, id);
    const fourth = await newMail();
    await t.server.whenIdle();
    heard.stop();
    const about = (thread: Thread) => heard.events.some((event) => JSON.stringify(event).includes(thread.id));
    assert.deepEqual([first, second, third, fourth].map(about), [true, false, true, false]);
  });

  test("an inbox that is removed is gone from its levels", async () => {
    const { inbox: second } = await t.connect({ address: "also@levels.example", agentAccess: true });
    const { id } = await agentWith({ [box.id]: "act", [second.id]: "read" });
    await t.server.removeInbox(t.person, second.id);
    const left = await device(id);
    assert.deepEqual([left.levels, left.inboxIds], [{ [box.id]: "act" }, [box.id]]);
    assert.deepEqual((await t.host.db.select().from(devices).where(eq(devices.id, id)).get())!.levels, { [box.id]: "act" });
  });

  test("and an agent that listens is told so when it had it, also when it was given it since", async () => {
    const { inbox: second } = await t.connect({ address: "also@levels.example", agentAccess: true });
    const had = await agentWith({ [box.id]: "act", [second.id]: "read" }, "Had");
    const given = await agentWith({ [box.id]: "act" }, "Given");
    const never = await agentWith({ [box.id]: "act" }, "Never");
    const listening = [had, given, never].map(({ caller }) => listen(t, caller));
    await t.server.updateDevice(t.person, given.id, { levels: { [box.id]: "act", [second.id]: "read" } });
    await newMail(second);
    await t.server.whenIdle();
    await t.server.removeInbox(t.person, second.id);
    await t.server.whenIdle();
    const gone = listening.map(({ events, stop }) => {
      stop();
      return events.filter((event) => event.type === "inbox.removed").map((event) => event.inboxId);
    });
    assert.deepEqual(gone, [[second.id], [second.id], []]);
  });
});

describe("the inbox's own switch", () => {
  let closed: Inbox;
  beforeEach(async () => {
    closed = (await t.connect({ address: "closed@levels.example", name: "Closed", history: [historyFromKnown] })).inbox;
  });
  const itNow = async () => (await t.server.listInboxes(t.person)).find((inbox) => inbox.id === closed.id)!;
  const isOpen = async () => (await itNow()).agentAccess;

  test("off, no level opens the inbox", async () => {
    const { caller } = await agentWith({ [closed.id]: "act" });
    const thread = await newMail(closed);
    assert.equal(await isOpen(), false);
    assert.deepEqual(await t.server.listInboxes(caller), []);
    await assert.rejects(t.server.thread(caller, thread.id), refuses("not_found", /No such thread/));
  });

  test("choosing the inbox for one agent turns it on, for that one alone", async () => {
    const waiting = await agentWith({ [closed.id]: "act", [box.id]: "read" }, "Waiting");
    const only = await agentWith({ [closed.id]: "read" }, "Only");
    const chosen = await agentWith({ [box.id]: "act" }, "Chosen");
    const { version } = await itNow();
    const person = listen(t);
    await t.server.updateDevice(t.person, chosen.id, { levels: { [box.id]: "act", [closed.id]: "read" } });
    await t.server.whenIdle();
    person.stop();
    assert.equal(await isOpen(), true);
    const told = person.events.flatMap((event) => (event.type === "inbox.changed" && event.inbox.id === closed.id ? [event.inbox] : []));
    assert.deepEqual(told.map((inbox) => [inbox.agentAccess, inbox.version]), [[true, version + 1]]);
    const sees = async (token: string) => (await t.server.listInboxes(await callerNow(token))).map((inbox) => inbox.id).sort();
    assert.deepEqual(await sees(chosen.token), [box.id, closed.id].sort());
    assert.deepEqual((await t.server.counts(await callerNow(chosen.token))).inboxes.map((counts) => counts.inboxId).sort(), [box.id, closed.id].sort());
    // Those that had been given it while it was off don't get in with it.
    assert.deepEqual(await sees(waiting.token), [box.id]);
    assert.deepEqual(await sees(only.token), []);
    assert.deepEqual((await device(waiting.id)).levels, { [box.id]: "read" });
    assert.deepEqual((await device(only.id)).levels, {});
  });

  test("turned off by a person and chosen again for an agent that had it, it is that one's again", async () => {
    await t.server.updateInbox(t.person, closed.id, { agentAccess: true });
    const chosen = await agentWith({ [closed.id]: "act" }, "Chosen");
    await t.server.updateInbox(t.person, closed.id, { agentAccess: false });
    await t.server.updateDevice(t.person, chosen.id, { levels: { [closed.id]: "read" } });
    assert.equal(await isOpen(), true);
    assert.deepEqual((await device(chosen.id)).levels, { [closed.id]: "read" });
  });

  test("an inbox that was on already stays with everybody that had it", async () => {
    const before = await agentWith({ [box.id]: "act" }, "Before");
    const other = await agentWith({ [closed.id]: "read" }, "Other");
    await t.server.updateDevice(t.person, other.id, { levels: { [box.id]: "read" } });
    assert.deepEqual((await device(before.id)).levels, { [box.id]: "act" });
    assert.equal(await isOpen(), false);
  });
});
