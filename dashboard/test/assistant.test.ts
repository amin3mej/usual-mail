// The page where the owner lets in an assistant that signs in, such as Claude or ChatGPT (docs/contract-agents.md,
// "Connecting an assistant"): the way there from another site, what it shows and asks, and where each answer leads.
import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { ServiceError } from "@usualmail/core";
import { CLAUDE, DESK } from "./fake-agents.ts";
import { GOOD_CODE, PERSON_DEVICE } from "./fake-service.ts";
import { asks, cookies, hiddenValue, setup, textOf } from "./helpers.ts";

const PAGE = "/oauth/authorize";
const BACK = "https://claude.ai/api/mcp/auth_callback";
type App = ReturnType<typeof setup>;

const refresh = (body: string) => /<meta http-equiv="refresh" content="0; url=([^"]*)">/.exec(body)?.[1]?.replaceAll("&amp;", "&");
const checked = (body: string) => [...body.matchAll(/<input type="(?:radio|checkbox)"[^>]*name="([^"]+)" value="([^"]*)" checked>/g)].map((m) => `${m[1]}=${m[2]}`);
const opener = (res: Response) => res.headers.get("cross-origin-opener-policy");
/** The person's answer, with one inbox to read unless the fields say otherwise. */
const allow = (app: App, fields: Record<string, string> = {}, request = asks()) =>
  app.post(PAGE, { request, answer: "allow", name: "Claude", "level-inb_northwind": "read", ...fields });
const answered = (app: App) => app.fake.callsTo("answerAgentSignIn").map((args) => args[2]);
/** Connects the same app once more, earlier. */
const connect = (app: App, id: string, name: string, createdAt: string) =>
  app.fake.devices.push({ id, name, kind: "agent", app: CLAUDE.id, inboxIds: ["inb_northwind"], levels: { inb_northwind: "read" }, createdAt });

describe("the way there", () => {
  test("sent here by another site, whose browser keeps the session's cookie back, a person goes on by themselves and comes to the question", async () => {
    const app = setup();
    const arrived = await app.page(`${PAGE}?${asks()}`, { token: null, headers: { "sec-fetch-site": "cross-site" } });
    assert.equal(arrived.status, 200);
    const to = refresh(arrived.body)!;
    assert.equal(to, `/sign-in?next=${encodeURIComponent(`${PAGE}?${asks()}`)}`);
    assert.ok(arrived.body.includes(`href="${to}"`), "a link for a browser that doesn't go on");
    assert.deepEqual(app.fake.methods(), [], "nothing about the request is looked at for somebody unknown");
    const on = await app.get(to);
    assert.equal(on.status, 303);
    assert.equal(on.headers.get("location"), `${PAGE}?${asks()}`);
  });

  test("somebody who isn't signed in is told why they are asked to, with the password and with a code, and comes to the question", async () => {
    for (const password of ["owner's password", null]) {
      const app = setup();
      app.fake.ownerFake.password = password;
      const next = `${PAGE}?${asks()}`;
      const page = await app.page(`/sign-in?next=${encodeURIComponent(next)}`, { token: null });
      assert.match(textOf(page.body), /An assistant asks to read your mail\. Sign in to your Usual Mail server to see which one, and to decide\./);
      const signIn = (fields: Record<string, string>) =>
        app.post("/sign-in", { _csrf: hiddenValue(page.body, "_csrf")!, next: hiddenValue(page.body, "next")!.replaceAll("&amp;", "&"), ...fields }, { token: null, headers: { cookie: [...cookies(page.res).values()].map((line) => line.split(";")[0]).join("; ") } });
      const wrong = await signIn(password ? { password: "wrong" } : { code: "wrong" });
      assert.equal(wrong.status, 401);
      assert.match(textOf(await wrong.text()), /An assistant asks to read your mail\./);
      const right = await signIn(password ? { password } : { code: GOOD_CODE });
      assert.equal(right.headers.get("location"), next);
    }
  });

  test("a page the assistant's own opened keeps its tie to it all the way, and no other page does", async () => {
    const app = setup();
    const next = encodeURIComponent(`${PAGE}?${asks()}`);
    const way = [
      await app.get(`${PAGE}?${asks()}`, { token: null }),
      await app.get(`/sign-in?next=${next}`, { token: null }),
      await app.get(`/sign-in?next=${next}`),
      await app.post("/sign-in", { next: `${PAGE}?${asks()}`, code: "x" }, { token: null }),
      await app.get(`${PAGE}?${asks()}`),
      await allow(app),
      await app.post(PAGE, { request: asks(), answer: "deny" }),
      await app.get(`${PAGE}?client_id=unknown`),
    ];
    for (const [index, res] of way.entries()) assert.equal(opener(res), "unsafe-none", `step ${index}`);
    const elsewhere = [await app.get("/"), await app.get("/sign-in", { token: null }), await app.get("/sign-in?next=/devices", { token: null }), await app.get("/devices", { token: null }), await app.get("/devices")];
    for (const res of elsewhere) assert.equal(opener(res), "same-origin");
  });
});

describe("the question", () => {
  test("shows who asks, by the name it gives itself and by what is proved, and where the answer goes", async () => {
    const app = setup();
    const { status, body } = await app.page(`${PAGE}?${asks()}`);
    assert.equal(status, 200);
    const text = textOf(body);
    assert.match(text, /Connect Claude\?/);
    assert.match(text, /It calls itself Claude It is from claude\.ai \(Anthropic\) Your answer goes to claude\.ai/);
    assert.match(text, /it goes to Anthropic, under their terms/);
    assert.doesNotMatch(text, /Usual Mail doesn't know/);
    assert.deepEqual(app.fake.callsTo("agentSignIn").map((args) => args[1]), [{ query: Object.fromEntries(new URLSearchParams(asks())) }]);
  });

  test("warns about an app it doesn't know, and about one on this computer", async () => {
    const app = setup();
    app.fake.agents.app = { ...DESK };
    const text = textOf((await app.page(`${PAGE}?${asks({ client_id: DESK.id })}`)).body);
    assert.match(text, /Usual Mail doesn't know desk\.example\./);
    assert.match(text, /Your answer goes to an app on this computer/);
    assert.match(text, /Any app on this computer can say that it is Desk\./);
    assert.match(text, /it goes to whoever runs the app/);
  });

  test("offers to read, or to read and draft, in each inbox, and chooses nothing", async () => {
    const app = setup();
    app.fake.inboxes.find((inbox) => inbox.id === "inb_personal")!.agentAccess = false;
    const { body } = await app.page(`${PAGE}?${asks()}`);
    assert.deepEqual(checked(body), ["level-inb_northwind=none", "level-inb_harbor=none", "level-inb_personal=none"]);
    assert.deepEqual([...body.matchAll(/name="level-inb_harbor" value="(\w+)"/g)].map((m) => m[1]), ["none", "read", "draft"]);
    assert.match(textOf(body), /Personal \(closed to agents; a choice here opens it for this one only\)/);
    assert.doesNotMatch(textOf(body), /Read, draft and act/);
  });

  test("without an inbox there is nothing to allow: only the way back", async () => {
    const app = setup();
    app.fake.inboxes = [];
    const { body } = await app.page(`${PAGE}?${asks()}`);
    assert.match(textOf(body), /There is no inbox here yet\./);
    assert.doesNotMatch(body, /value="allow"/);
    assert.match(body, /value="deny"/);
  });
});

describe("a yes", () => {
  test("carries the request back whole with what was chosen, and goes back to the app by itself", async () => {
    const app = setup();
    const page = await app.page(`${PAGE}?${asks()}`);
    const request = hiddenValue(page.body, "request")!.replaceAll("&amp;", "&");
    assert.equal(request, asks());
    const res = await allow(app, { name: "  Claude at work ", "level-inb_harbor": "draft", "level-inb_personal": "act" }, request);
    assert.equal(res.status, 200);
    assert.deepEqual(answered(app), [{ allow: true, name: "Claude at work", levels: { inb_northwind: "read", inb_harbor: "draft" } }], "to act can't be given here");
    assert.deepEqual(app.fake.callsTo("answerAgentSignIn")[0]![1], { query: Object.fromEntries(new URLSearchParams(asks())) });
    const body = await res.text();
    const to = new URL(refresh(body)!);
    assert.equal(`${to.origin}${to.pathname}`, BACK);
    assert.deepEqual([to.searchParams.get("code"), to.searchParams.get("state")], ["umc_sample_code", "state-1"]);
    assert.ok(body.includes(`href="${to.href.replaceAll("&", "&amp;")}"`), "a link for a browser that doesn't go on");
    assert.match(textOf(body), /Going back to claude\.ai to finish\./);
  });

  test("with nothing chosen, or without a name, asks again with what was said, and lets nothing in", async () => {
    const app = setup();
    const nothing = await allow(app, { "level-inb_northwind": "none", name: "Mine" });
    assert.equal(nothing.status, 400);
    const again = await nothing.text();
    assert.match(textOf(again), /Choose what it may do in at least one inbox, or don't allow it\./);
    assert.match(again, /name="name" value="Mine"/);
    const nameless = await allow(app, { name: " ", "level-inb_harbor": "draft" });
    assert.equal(nameless.status, 400);
    const asked = await nameless.text();
    assert.match(textOf(asked), /Type a name for it\./);
    assert.deepEqual(checked(asked), ["level-inb_northwind=read", "level-inb_harbor=draft", "level-inb_personal=none"]);
    assert.deepEqual(answered(app), []);
  });

  test("what the server refuses is said with the choices as they were", async () => {
    const app = setup();
    app.fake.failNext("answerAgentSignIn", new ServiceError("invalid", "The connection to replace isn't one of this app's"));
    const res = await allow(app, { "level-inb_harbor": "draft" });
    assert.equal(res.status, 400);
    const body = await res.text();
    assert.match(textOf(body), /The connection to replace isn't one of this app's/);
    assert.deepEqual(checked(body), ["level-inb_northwind=read", "level-inb_harbor=draft", "level-inb_personal=none"]);
    assert.equal(refresh(body), undefined);
  });

  test("the app's one earlier connection is offered to be replaced, and kept when the person says so", async () => {
    const app = setup();
    connect(app, "dev_old", "Claude at home", "2026-10-02T08:30:00Z");
    const { body } = await app.page(`${PAGE}?${asks()}`);
    assert.match(textOf(body), /End its earlier connection, “Claude at home” of 2 Oct 2026, 08:30 UTC/);
    assert.ok(checked(body).includes("replaces=dev_old"));
    await allow(app, { replaces: "dev_old" });
    await allow(app);
    assert.deepEqual(answered(app).map((answer) => (answer as { replaces?: string }).replaces), ["dev_old", undefined]);
  });

  test("of several earlier ones, the person says which, and none is chosen for them", async () => {
    const app = setup();
    connect(app, "dev_old", "Claude at home", "2026-10-02T08:30:00Z");
    connect(app, "dev_older", "Claude on the train", "2026-09-02T08:30:00Z");
    const { body } = await app.page(`${PAGE}?${asks()}`);
    assert.match(body, /<option value="" selected>None, keep them all<\/option><option value="dev_old">Claude at home, 2 Oct 2026, 08:30 UTC<\/option><option value="dev_older">/);
    await allow(app, { replaces: "" });
    await allow(app, { replaces: "dev_older" });
    assert.deepEqual(answered(app).map((answer) => (answer as { replaces?: string }).replaces), [undefined, "dev_older"]);
  });
});

// A cookie doesn't know ports: an app that answers at another port of this same host would get the person's session.
describe("an app that answers at this same host", () => {
  const NEXT_DOOR = "http://localhost:51789/callback";
  const session = (res: Response) => [...cookies(res)].find(([name]) => name.endsWith("usual-mail-session"))?.[1];
  const from = (redirectUri: string, origin?: string) => {
    const app = setup(origin ? { origin } : {});
    app.fake.agents.redirectUri = redirectUri;
    return app;
  };

  test("a yes signs this browser out before it goes there, and says so", async () => {
    const app = from(NEXT_DOOR);
    const res = await allow(app);
    assert.equal(res.status, 200);
    assert.match(session(res)!, /^usual-mail-session=; Max-Age=0; Path=\//);
    // Once the answer is given, and this browser's own.
    assert.deepEqual(app.fake.methods().slice(-2), ["answerAgentSignIn", "revokeDevice"]);
    assert.equal(app.fake.callsTo("revokeDevice")[0]![1], PERSON_DEVICE);
    const body = await res.text();
    assert.ok(refresh(body)!.startsWith(`${NEXT_DOOR}?code=umc_sample_code`));
    assert.match(textOf(body), /Going back to the app on this computer to finish\..* You are signed out in this browser now\./);
    assert.equal((await app.get("/devices")).headers.get("location"), "/sign-in?next=%2Fdevices");
  });

  test("whatever names the host: the address, the proxy in front, capitals, https", async () => {
    const forwarded = { headers: { "x-forwarded-host": "Mail.example" } };
    const ways: [App, Parameters<App["post"]>[2]][] = [
      [from("https://mail.example:8443/callback", "https://mail.example"), {}],
      [from("https://mail.example/callback", "http://10.0.0.2:8484"), forwarded],
      [from("http://127.0.0.1:51789/callback", "http://127.0.0.1:8484"), {}],
      [from("http://[::1]:51789/callback", "http://[::1]:8484"), {}],
    ];
    for (const [app, options] of ways) {
      const res = await app.post(PAGE, { request: asks(), answer: "allow", name: "Claude", "level-inb_northwind": "read" }, options);
      assert.match(session(res) ?? "", /Max-Age=0/, app.origin);
      assert.equal(app.fake.callsTo("revokeDevice").length, 1);
    }
  });

  test("an app anywhere else leaves this browser signed in", async () => {
    for (const elsewhere of [BACK, "http://127.0.0.1:51789/callback", "http://app.localhost:51789/callback", "https://localhost.example/callback"]) {
      const app = from(elsewhere);
      const res = await allow(app);
      assert.equal(session(res), undefined, elsewhere);
      assert.deepEqual(app.fake.callsTo("revokeDevice"), []);
      assert.doesNotMatch(await res.text(), /signed out/);
    }
  });

  test("without a yes the person isn't led there, and stays signed in", async () => {
    const app = from(NEXT_DOOR);
    const denied = await app.post(PAGE, { request: asks(), answer: "deny" });
    app.fake.agents.refused = "The app didn't send the proof key this server needs (PKCE with S256).";
    for (const res of [denied, await app.get(`${PAGE}?${asks()}`), await allow(app)]) {
      const body = await res.text();
      assert.match(textOf(body), /Nothing was let in\. You can close this page, and stop waiting in the app\./);
      assert.doesNotMatch(body, /51789/);
      assert.equal(session(res), undefined);
    }
    assert.deepEqual(app.fake.callsTo("revokeDevice"), []);
  });
});

describe("a no, and a request that can't be granted", () => {
  test("don't allow tells the app no only when the person goes back there", async () => {
    const app = setup();
    const res = await app.post(PAGE, { request: asks(), answer: "deny", "level-inb_northwind": "read", name: "Claude" });
    assert.equal(res.status, 200);
    assert.deepEqual(answered(app), [{ allow: false }]);
    const body = await res.text();
    assert.equal(refresh(body), undefined, "anybody can send a person here with an address of their own");
    assert.match(body, new RegExp(`href="${BACK.replaceAll(".", "\\.")}\\?error=access_denied&amp;state=state-1&amp;iss=`));
    assert.match(textOf(body), /Nothing was let in\./);
  });

  test("a form without an answer lets nothing in", async () => {
    const app = setup();
    await app.post(PAGE, { request: asks(), name: "Claude", "level-inb_northwind": "read" });
    assert.deepEqual(answered(app), [{ allow: false }]);
  });

  test("what this server doesn't do is said here, with the way back, whether it was asked or answered", async () => {
    const app = setup();
    app.fake.agents.refused = "The app didn't send the proof key this server needs (PKCE with S256).";
    for (const res of [await app.get(`${PAGE}?${asks()}`), await allow(app)]) {
      assert.equal(res.status, 400);
      const body = await res.text();
      assert.match(textOf(body), /Not connected Nothing was let in\. .*The app didn't send the proof key/);
      assert.equal(refresh(body), undefined);
      assert.match(body, /href="https:\/\/claude\.ai\/api\/mcp\/auth_callback\?error=invalid_request/);
    }
  });

  test("a request that can't be trusted to say where the answer goes leads nowhere", async () => {
    const app = setup();
    const request = asks({ client_id: "https://unknown.example/client.json", redirect_uri: "https://evil.example/" });
    for (const res of [await app.get(`${PAGE}?${request}`), await allow(app, {}, request), await app.post(PAGE, { request, answer: "deny" })]) {
      assert.equal(res.status, 400);
      const body = await res.text();
      assert.match(textOf(body), /This can't be connected/);
      assert.doesNotMatch(body, /evil\.example|unknown\.example/);
      assert.equal(refresh(body), undefined);
    }
  });

  test("a parameter that is there twice is refused before the server looks at it", async () => {
    const app = setup();
    const twice = `${asks()}&redirect_uri=${encodeURIComponent("https://evil.example/")}`;
    for (const res of [await app.get(`${PAGE}?${twice}`), await allow(app, {}, twice)]) {
      assert.equal(res.status, 400);
      assert.match(textOf(await res.text()), /This address says something twice/);
    }
    assert.deepEqual(app.fake.methods(), []);
  });
});
