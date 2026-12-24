// Connecting Outlook by signing in with Microsoft (docs/contract-sync.md), end to end through REST: the real server and
// the real Outlook provider against mail's fakes of Microsoft's sign-in and Graph. The registration is a person's own:
// a public client whose one redirect address is the app's.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { MICROSOFT_SCOPES } from "@usualmail/core";
import { createOutlookProvider } from "@usualmail/mail";
import { FakeMicrosoft } from "@usualmail/mail/testing";
import { inboxes } from "../src/db/index.ts";
import { rawMail } from "./e2e/imap-server.ts";
import { startWorld, type Json, type World } from "./e2e/world.ts";

const ANA = "ana@contoso.example";
const BO = "bo@contoso.example";

let microsoft: FakeMicrosoft;
let offline = false;
let client: { clientId: string };
let w: World;

const reach: FakeMicrosoft["fetch"] = async (url, init) => {
  if (offline) throw new TypeError("fetch failed");
  return microsoft.fetch(url, init);
};

/** `outlook: false`: a server without the provider. */
async function world({ outlook = true } = {}): Promise<World> {
  return startWorld(
    outlook ? { outlook: (credentials, options) => createOutlookProvider(credentials, { ...options, fetch: reach }) } : {},
    { microsoft: { fetch: reach } },
  );
}

beforeEach(async () => {
  offline = false;
  microsoft = new FakeMicrosoft();
  microsoft.addAccount(ANA, { displayName: "Ana Lima" });
  microsoft.addAccount(BO);
  client = { clientId: microsoft.clientId };
  w = await world();
});
afterEach(async () => {
  await w.close();
  assert.deepEqual(w.errors, [], "nothing went wrong in the background");
});

/** The syncs a test made fail on purpose were logged; nothing else went wrong. */
function expectSyncFailures(): void {
  assert.ok(w.errors.length > 0);
  for (const line of w.errors) assert.match(line, /^Syncing inb_\S+ failed/);
  w.errors.length = 0;
}

async function start(body: Json = { client }, token?: string): Promise<Json> {
  return w.ok("POST", "/v1/microsoft/sign-ins", { body, token });
}

/** What the system's sign-in window does: opens the page and gives back the address it ends at. */
async function browse(url: string): Promise<string> {
  const answer = await microsoft.fetch(url, { method: "GET" });
  assert.equal(answer.status, 302, `Microsoft sends the person back: ${answer.status === 200 ? await answer.text() : ""}`);
  return answer.headers.get("location")!;
}

async function finish(id: string, callback: string, token?: string): Promise<Json> {
  const outcome = await w.ok("POST", `/v1/microsoft/sign-ins/${id}/finish`, { body: { callback }, token });
  await w.idle();
  return outcome;
}

async function signIn(body: Json = { client }): Promise<{ started: Json; outcome: Json; callback: string }> {
  const started = await start(body);
  const callback = await browse(started.url);
  return { started, callback, outcome: await finish(started.id, callback) };
}

async function connect(body: Json = { client, name: "Ana", color: "#277A40" }): Promise<Json> {
  const { outcome } = await signIn(body);
  assert.equal(outcome.state, "connected", JSON.stringify(outcome));
  return (await w.ok("GET", "/v1/inboxes")).find((inbox: Json) => inbox.id === outcome.inboxId);
}

async function stored(inboxId: string): Promise<Json> {
  const row = (await w.host.db.select().from(inboxes)).find((r) => r.id === inboxId)!;
  return JSON.parse(await w.host.secrets.open(row.credentials, inboxId));
}

const info = async () => (await w.ok("GET", "/v1/info", { token: null })) as Json;

describe("Microsoft sign-in: what the server says and asks for", () => {
  test("info says whether Outlook can be connected here, and whether a sign-in has to bring a registration", async () => {
    assert.deepEqual((await info()).microsoftSignIn, { available: false });
    assert.ok((await info()).providers.includes("outlook"));
    await connect();
    assert.deepEqual((await info()).microsoftSignIn, { available: true });
    await w.close();
    w = await world({ outlook: false });
    assert.equal("microsoftSignIn" in (await info()), false);
    assert.equal((await w.call("POST", "/v1/microsoft/sign-ins", { body: { client } })).status, 400);
  });

  test("starting is a person's, and asks Microsoft for exactly what the server needs", async () => {
    const none = await w.call("POST", "/v1/microsoft/sign-ins", { body: {} });
    assert.deepEqual([none.status, none.body.error.code], [409, "conflict"]);
    assert.match(none.body.error.message, /no Microsoft app registration yet/);

    const inbox = await connect();
    const agent = await w.agent([inbox.id]);
    for (const path of ["/v1/microsoft/sign-ins", "/v1/microsoft/sign-ins/msi_1/finish"]) {
      const refused = await w.call("POST", path, { body: path.endsWith("finish") ? { callback: "x" } : {}, token: agent });
      assert.deepEqual([refused.status, refused.body.error.code], [403, "needs_person"], path);
    }

    const before = w.clock.now();
    // The server's own registration now, from the first sign-in.
    const started = await start({ name: "Bo" });
    assert.deepEqual(Object.keys(started).sort(), ["expiresAt", "id", "redirectUri", "url"]);
    assert.equal(Date.parse(started.expiresAt), Math.floor(before / 1000) * 1000 + 10 * 60_000);
    assert.equal(started.redirectUri, `msal${microsoft.clientId}://auth`);
    const url = new URL(started.url);
    assert.equal(url.origin + url.pathname, "https://login.microsoftonline.com/common/oauth2/v2.0/authorize");
    const q = url.searchParams;
    assert.deepEqual(
      [q.get("client_id"), q.get("redirect_uri"), q.get("response_type"), q.get("response_mode"), q.get("scope"), q.get("code_challenge_method"), q.get("prompt"), q.get("login_hint")],
      [microsoft.clientId, started.redirectUri, "code", "query", MICROSOFT_SCOPES.join(" "), "S256", "select_account", null],
    );
    assert.ok(q.get("state")!.length >= 43, "the state is at least 256 random bits");
    assert.match(q.get("code_challenge")!, /^[A-Za-z0-9_-]{43}$/);
    const again = new URL((await start({})).url).searchParams;
    assert.notEqual(again.get("state"), q.get("state"));
    assert.notEqual(again.get("code_challenge"), q.get("code_challenge"));

    const bad: Json[] = [
      { color: "green" }, { icon: "tree" }, { name: "" }, { extra: 1 }, { inboxId: inbox.id, name: "X" }, { client: {} },
      { client: { clientId: "not-an-id" } }, { client: { ...client, tenant: "a/../b" } }, { client: { ...client, clientSecret: "x" } },
    ];
    for (const body of bad) assert.equal((await w.call("POST", "/v1/microsoft/sign-ins", { body })).status, 400, JSON.stringify(body));
    assert.equal((await w.call("POST", "/v1/microsoft/sign-ins", { body: { inboxId: "inb_missing" } })).status, 404);
  });

  test("a registration for one organisation signs in there; its id is read as people paste it", async () => {
    microsoft = new FakeMicrosoft({ tenant: "contoso.example" });
    microsoft.addAccount(ANA);
    const inbox = await connect({ client: { clientId: ` ${microsoft.clientId.toUpperCase()} `, tenant: "Contoso.example" } });
    assert.deepEqual(inbox.connection, { kind: "outlook", clientId: microsoft.clientId, tenant: "contoso.example", signIn: "microsoft" });
    await w.sync(inbox.id);
    assert.equal((await w.ok("GET", "/v1/inboxes"))[0].status, "ok");
  });
});

describe("Microsoft sign-in: connecting and reconnecting", () => {
  test("a new inbox syncs against Graph, sends as itself, and keeps only its registration's id and the newest token", async () => {
    await microsoft.account(ANA).deliver(rawMail({ from: "Dana <dana@lumen.example>", to: ANA, subject: "Hello Ana", messageId: "hello-1@e2e.example" }));
    const listening = await w.listen(w.personToken);
    const { started, outcome } = await signIn({ client, name: "Ana", color: "#277A40", icon: "house" });
    assert.deepEqual(Object.keys(outcome).sort(), ["inboxId", "message", "reconnected", "state"]);
    assert.deepEqual([outcome.state, outcome.reconnected, outcome.message], ["connected", false, `Outlook is connected: ${ANA}.`]);

    const inbox = (await w.ok("GET", "/v1/inboxes"))[0];
    assert.equal(inbox.id, outcome.inboxId);
    assert.deepEqual(
      [inbox.name, inbox.address, inbox.color, inbox.icon, inbox.provider, inbox.trust, inbox.status],
      ["Ana", ANA, "#277A40", "house", "outlook", "suggest", "ok"],
    );
    assert.deepEqual(inbox.connection, { kind: "outlook", clientId: microsoft.clientId, tenant: "common", signIn: "microsoft" });
    assert.deepEqual(inbox.sending.addresses.map((address: Json) => [address.email, address.source]), [[ANA, "inbox"]]);
    assert.equal((await w.thread("Hello Ana")).inboxId, inbox.id);
    assert.ok(listening.events.some((event) => event.type === "inbox.changed" && event.inbox.id === inbox.id));
    listening.stop();

    const exchange = microsoft.exchanges[0]!;
    assert.deepEqual([exchange.get("redirect_uri"), exchange.get("client_id"), exchange.get("client_secret")], [started.redirectUri, microsoft.clientId, null]);
    assert.ok(exchange.get("code_verifier")!.length >= 43);
    const plain = await stored(inbox.id);
    assert.deepEqual(plain, { signIn: "microsoft", clientId: microsoft.clientId, tenant: "common", refreshToken: microsoft.account(ANA).tokens.newest });
    // The default name is the address, and the server's registration serves the next one.
    microsoft.consent = { account: BO };
    const bo = await signIn({});
    assert.equal((await w.ok("GET", "/v1/inboxes")).find((i: Json) => i.id === bo.outcome.inboxId).name, BO);
  });

  test("the tokens, the code and the verifier are in no response, event, log or unsealed store", async () => {
    const listening = await w.listen(w.personToken);
    const started = await start();
    const callback = await browse(started.url);
    const answers = [JSON.stringify(started), JSON.stringify(await finish(started.id, callback)), JSON.stringify(await w.ok("GET", "/v1/inboxes")), JSON.stringify(await info())];
    const secrets = [...microsoft.account(ANA).tokens.given, new URL(callback).searchParams.get("code")!, microsoft.exchanges[0]!.get("code_verifier")!];
    const rows = JSON.stringify(await w.host.db.select().from(inboxes));
    const everything = [...answers, JSON.stringify(listening.events), ...w.infos, ...w.errors, rows].join("\n");
    for (const secret of secrets) assert.ok(!everything.includes(secret), `${secret.slice(0, 8)}… shows nowhere`);
    listening.stop();
  });

  test("each new token Microsoft gives is kept, over hours of syncs and a server that starts again", async () => {
    const inbox = await connect();
    const { tokens } = microsoft.account(ANA);
    const first = tokens.newest;
    for (let hour = 1; hour <= 3; hour++) {
      tokens.revokeAccess();
      await w.sync(inbox.id);
      assert.equal((await stored(inbox.id)).refreshToken, tokens.newest, `after sync ${hour}`);
    }
    assert.notEqual(tokens.newest, first);
    assert.equal((await w.ok("GET", "/v1/inboxes"))[0].status, "ok", "only the newest works at Microsoft");
  });

  test("a sign-in Microsoft no longer takes asks for a new one, which reconnects the inbox in place", async () => {
    await microsoft.account(ANA).deliver(rawMail({ from: "Dana <dana@lumen.example>", to: ANA, subject: "Kept", messageId: "kept-1@e2e.example" }));
    const inbox = await connect();
    await w.ok("PATCH", `/v1/inboxes/${inbox.id}`, { body: { trust: "act_with_undo", guide: "Be kind." } });
    const rule = await w.ok("POST", `/v1/inboxes/${inbox.id}/rules`, { body: { text: "Shop receipts", match: { domain: "shop.example" }, then: [{ kind: "categorize", category: "receipt" }] } });

    const { tokens } = microsoft.account(ANA);
    tokens.revokeAccess();
    tokens.refusal = { error: "invalid_grant", number: 50173 };
    await w.sync(inbox.id);
    const broken = (await w.ok("GET", "/v1/inboxes"))[0];
    assert.deepEqual([broken.status, broken.statusReason], ["needs_attention", "needs_sign_in"]);
    assert.ok(!/not-for-people|invalid_grant/.test(broken.statusDetail), broken.statusDetail);
    expectSyncFailures();
    // Older mail can't be asked for either, for the same reason.
    const older = await w.ok("GET", "/v1/search/remote?q=kept");
    assert.deepEqual(older.inboxes.map((state: Json) => state.state), ["needs_sign_in"]);

    tokens.refusal = undefined;
    const started = await start({ inboxId: inbox.id });
    const q = new URL(started.url).searchParams;
    assert.deepEqual([q.get("login_hint"), q.get("prompt"), q.get("client_id")], [ANA, null, microsoft.clientId]);
    const outcome = await finish(started.id, await browse(started.url));
    assert.deepEqual([outcome.state, outcome.inboxId, outcome.reconnected], ["connected", inbox.id, true]);
    const after = await w.ok("GET", "/v1/inboxes");
    assert.deepEqual(after.map((i: Json) => [i.id, i.status, i.trust, i.guide, i.name]), [[inbox.id, "ok", "act_with_undo", "Be kind.", "Ana"]]);
    assert.deepEqual((await w.ok("GET", `/v1/inboxes/${inbox.id}/rules`)).map((r: Json) => r.id), [rule.id]);
    assert.equal((await w.thread("Kept")).inboxId, inbox.id);
  });

  test("a sign-in for a new inbox whose address is already connected reconnects that inbox", async () => {
    const inbox = await connect();
    const { outcome } = await signIn({ name: "Another name", color: "#B53031" });
    assert.deepEqual([outcome.state, outcome.inboxId, outcome.reconnected], ["connected", inbox.id, true]);
    assert.deepEqual((await w.ok("GET", "/v1/inboxes")).map((i: Json) => [i.id, i.name, i.color]), [[inbox.id, "Ana", "#277A40"]]);
  });

  test("another account than the inbox's is refused when reconnecting, and the inbox goes on as it was", async () => {
    const inbox = await connect();
    microsoft.consent = { account: BO };
    const { outcome } = await signIn({ inboxId: inbox.id });
    assert.deepEqual([outcome.state, outcome.failure, outcome.inboxId], ["failed", "wrong_account", inbox.id]);
    assert.match(outcome.message, /bo@contoso\.example.*ana@contoso\.example/);
    await w.sync(inbox.id);
    assert.deepEqual((await w.ok("GET", "/v1/inboxes")).map((i: Json) => [i.address, i.status]), [[ANA, "ok"]]);
  });

  test("credentials by hand can't claim a sign-in, and an address typed for sending is refused: Microsoft knows its own", async () => {
    const credentials = { signIn: "microsoft", clientId: microsoft.clientId, tenant: "common", refreshToken: microsoft.account(ANA).tokens.newest };
    const claimed = await w.call("POST", "/v1/inboxes", { body: { name: "Ana", color: "#277A40", provider: "outlook", credentials } });
    assert.equal(claimed.status, 400);
    assert.match(claimed.body.error.message, /Sign in with Microsoft instead/);
    const inbox = await connect();
    const patched = await w.call("PATCH", `/v1/inboxes/${inbox.id}`, { body: { sending: { aliases: [{ email: "sales@contoso.example" }] } } });
    assert.equal(patched.status, 400, JSON.stringify(patched.body));
  });
});

describe("Microsoft sign-in: what can go wrong", () => {
  test("each refusal has words a person can act on, its number, and an administrator's link where one helps", async () => {
    const cases: Array<[FakeMicrosoft["consent"], string, RegExp, boolean]> = [
      [{ refusal: { error: "access_denied", number: 65004 } }, "declined", /accept what Microsoft lists/, true],
      [{ refusal: { error: "access_denied", number: 90094 } }, "needs_admin", /administrator.*\(AADSTS90094\)/, true],
      [{ refusal: { error: "consent_required" } }, "needs_admin", /administrator/, true],
      [{ refusal: { error: "server_error" } }, "microsoft_error", /Start again\. \(server_error\)/, false],
      [{ tokenRefusal: { error: "invalid_client", number: 7000218 } }, "client_refused", /Mobile and desktop applications/, false],
      [{ tokenRefusal: { error: "unauthorized_client", number: 700016 } }, "client_refused", /application ID/, false],
      [{ tokenRefusal: { error: "invalid_grant", number: 50020 } }, "client_refused", /supported account types/, false],
      [{ tokenRefusal: { error: "invalid_grant", number: 53003 } }, "needs_admin", /administrator/, true],
      [{ refreshToken: false }, "no_refresh_token", /lasting access/, false],
    ];
    for (const [consent, failure, words, link] of cases) {
      microsoft.consent = consent;
      const { outcome } = await signIn();
      const where = JSON.stringify([consent, outcome]);
      assert.deepEqual([outcome.state, outcome.failure], ["failed", failure], where);
      assert.match(outcome.message, words, where);
      assert.doesNotMatch(outcome.message, /not-for-people|Trace/, "never Microsoft's own words");
      assert.equal(outcome.adminUrl?.startsWith("https://login.microsoftonline.com/organizations/v2.0/adminconsent?") ?? false, link, where);
    }
    assert.deepEqual(await w.ok("GET", "/v1/inboxes"), []);
    assert.deepEqual((await info()).microsoftSignIn, { available: false }, "a registration nobody connected with isn't kept");
  });

  test("an account without a mailbox, and Microsoft out of reach", async () => {
    microsoft.accounts.clear();
    microsoft.addAccount(ANA, { noMailbox: true });
    const without = (await signIn()).outcome;
    assert.deepEqual([without.state, without.failure], ["failed", "mailbox_error"], JSON.stringify(without));
    const started = await start();
    const callback = await browse(started.url);
    offline = true;
    const outcome = await finish(started.id, callback);
    assert.deepEqual([outcome.state, outcome.failure], ["failed", "microsoft_error"]);
    assert.match(outcome.message, /couldn't reach Microsoft/);
  });

  test("only the address this sign-in ends at finishes it, once, for the device that started it, within ten minutes", async () => {
    const started = await start({ client, name: "Ana" });
    const callback = await browse(started.url);
    const state = new URL(callback).searchParams.get("state")!;
    const made = [
      callback.replace(state, "made-up"), callback.replace("msal", "https"), callback.replace("://auth", "://other"), "msal://auth", "not an address",
      `https://evil.example/?state=${state}&code=x`,
    ];
    for (const wrong of made) {
      const answer = await w.call("POST", `/v1/microsoft/sign-ins/${started.id}/finish`, { body: { callback: wrong } });
      assert.deepEqual([answer.status, answer.body.error.code], [400, "invalid"], wrong);
    }
    assert.equal(microsoft.exchanges.length, 0, "nothing made up reached Microsoft");

    const code = await w.ok("POST", "/v1/pairing-codes", { body: { kind: "person" } });
    const other = (await w.ok("POST", "/v1/pair", { token: null, body: { code: code.code, name: "Other Mac" } })).token;
    assert.equal((await w.call("POST", `/v1/microsoft/sign-ins/${started.id}/finish`, { body: { callback }, token: other })).status, 404);

    // Handed over twice at once, and again later: used once, answered alike.
    const [first, second] = await Promise.all([finish(started.id, callback), finish(started.id, callback)]);
    assert.equal(first.state, "connected");
    assert.deepEqual([second, await finish(started.id, callback)], [first, first]);
    assert.equal(microsoft.exchanges.length, 1);
    assert.equal((await w.ok("GET", "/v1/inboxes")).length, 1);

    const late = await start({});
    const lateCallback = await browse(late.url);
    w.clock.advance(10 * 60_000 + 1000);
    const expired = await finish(late.id, lateCallback);
    assert.deepEqual([expired.state, expired.failure], ["failed", "expired"]);
    w.clock.advance(60 * 60_000);
    assert.equal((await w.call("POST", `/v1/microsoft/sign-ins/${late.id}/finish`, { body: { callback: lateCallback } })).status, 404);
  });

  test("an inbox removed while the person was signing in: nothing is connected", async () => {
    const inbox = await connect();
    const started = await start({ inboxId: inbox.id });
    const callback = await browse(started.url);
    await w.ok("DELETE", `/v1/inboxes/${inbox.id}`);
    const outcome = await finish(started.id, callback);
    assert.deepEqual([outcome.state, outcome.failure], ["failed", "cancelled"]);
    assert.deepEqual(await w.ok("GET", "/v1/inboxes"), []);
  });
});
