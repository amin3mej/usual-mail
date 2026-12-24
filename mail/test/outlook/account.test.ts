/** The sign-in with Microsoft (refresh tokens that change with every use, refusals) and what an account says of itself. */
import assert from "node:assert/strict";
import { describe, it, mock } from "node:test";
import { inspect } from "node:util";
import { SIGN_IN_REFUSED } from "@usualmail/core";
import { createOutlookProvider, MicrosoftTokenError, type TokenRefusal } from "../../src/outlook/index.ts";
import { ADDRESS, failure, HOUR, MINUTE, outgoing, setup } from "./setup.ts";

const TOKENS = /login\.microsoftonline\.com/;

function tokenRequests(requests: readonly { url: string; body: string }[]): URLSearchParams[] {
  return requests.filter(({ url }) => TOKENS.test(url)).map(({ body }) => new URLSearchParams(body));
}

describe("Outlook: refresh tokens", () => {
  it("asks for the scopes with the registration's id and secret, at its tenant", async () => {
    const { fake, provider } = setup({ tenant: "organization.example" });
    const first = fake.tokens.newest;
    await provider.verify();
    const [request] = fake.requests.filter(({ url }) => TOKENS.test(url));
    assert.equal(request!.url, "https://login.microsoftonline.com/organization.example/oauth2/v2.0/token");
    assert.equal(request!.headers["content-type"], "application/x-www-form-urlencoded");
    assert.deepEqual(Object.fromEntries(new URLSearchParams(request!.body)), {
      client_id: fake.credentials.clientId, client_secret: fake.credentials.clientSecret, grant_type: "refresh_token", refresh_token: first, scope: "offline_access User.Read Mail.ReadWrite Mail.Send",
    });
    assert.deepEqual(provider.connection(), { kind: "outlook", clientId: fake.credentials.clientId, tenant: "organization.example" });
  });

  it("a registration without a secret sends none, and the tenant is common when none is given", async () => {
    const { fake, provider } = setup({ publicClient: true });
    assert.deepEqual(await provider.verify(), { address: ADDRESS });
    assert.equal(tokenRequests(fake.requests)[0]!.has("client_secret"), false);
    assert.deepEqual(provider.connection(), { kind: "outlook", clientId: fake.credentials.clientId, tenant: "common" });
  });

  it("hands each new refresh token over, and waits for it to be kept, before the access token with it is used", async () => {
    const kept: string[] = [];
    let store = (): void => {};
    const { fake, provider, clock } = setup({ strictTokens: true }, {
      onRefreshToken: (token) => new Promise<void>((resolve) => {
        store = () => {
          kept.push(token);
          resolve();
        };
      }),
    });
    const graph = () => fake.requests.filter(({ url }) => !TOKENS.test(url)).length;
    const verified = provider.verify();
    while (fake.tokens.given.length === 1) await new Promise((resolve) => setTimeout(resolve, 1));
    await new Promise((resolve) => setTimeout(resolve, 10));
    assert.equal(graph(), 0, "nothing is asked of Graph while the new refresh token isn't kept");
    store();
    assert.deepEqual(await verified, { address: ADDRESS });
    assert.deepEqual(kept, [fake.tokens.newest]);
    // An hour later the access token has run out. The old refresh token no longer works, so the newest must be used.
    clock.pass(HOUR);
    const again = provider.sync(null);
    while (fake.tokens.given.length === 2) await new Promise((resolve) => setTimeout(resolve, 1));
    await new Promise((resolve) => setTimeout(resolve, 5));
    store();
    await again;
    assert.deepEqual(kept, fake.tokens.given.slice(1));
  });

  it("renews once for all requests made at once, and not again while the access token is good", async () => {
    const { fake, provider, clock } = setup({ latencyMs: 2 });
    await Promise.all([provider.verify(), provider.sendAddresses!(), provider.sync(null), provider.search!({ words: ["x"], phrases: [], exclude: [] }, { limit: 5 })]);
    assert.equal(tokenRequests(fake.requests).length, 1);
    clock.pass(58 * MINUTE);
    await provider.sync(null);
    assert.equal(tokenRequests(fake.requests).length, 1);
    // A minute before it runs out it is renewed, so none runs out on its way.
    clock.pass(MINUTE + 1000);
    await provider.sync(null);
    assert.equal(tokenRequests(fake.requests).length, 2);
  });

  it("does nothing with a new sign-in the server couldn't keep, and hands it over again at the next try", async () => {
    let broken = true;
    const kept: string[] = [];
    const { fake, provider } = setup({}, {
      onRefreshToken: (token) => {
        if (broken) throw new Error(`UPDATE inboxes SET token = '${token}' failed`);
        kept.push(token);
      },
    });
    const error = await failure(provider.verify());
    assert.match(error.message, /couldn't keep the new sign-in/);
    assert.notEqual(error.name, SIGN_IN_REFUSED);
    assertNoSecret(error);
    assert.equal(fake.requests.length, 1);
    broken = false;
    assert.deepEqual(await provider.verify(), { address: ADDRESS });
    assert.deepEqual(kept, [fake.tokens.newest]);
    assert.equal(tokenRequests(fake.requests).length, 1, "the same access token, so no other refresh");
  });

  it("waits when the token endpoint is busy or down, and goes on once it answers", async () => {
    const { fake, provider, clock } = setup();
    fake.failNext(1, { status: 429, retryAfter: 20, match: TOKENS });
    fake.failNext(1, { status: 503, match: TOKENS });
    fake.failNext(1, { drop: "before", match: TOKENS });
    assert.deepEqual(await provider.verify(), { address: ADDRESS });
    assert.ok(clock.waits[0]! >= 20_000);
    assert.equal(clock.waits.length, 3);
  });

  it("a token endpoint that stays down is no refused sign-in: nothing asks the person to sign in again", async () => {
    for (const fault of [{ status: 503 }, { drop: "never" as const }]) {
      const { fake, provider } = setup();
      fake.failNext(100, { ...fault, match: TOKENS });
      const error = await failure(provider.verify());
      assert.notEqual(error.name, SIGN_IN_REFUSED);
      assert.match(error.message, /couldn't renew this inbox's sign-in just now|Couldn't reach Microsoft/);
      assertNoSecret(error);
    }
  });

  it("a refused refresh asks for a new sign-in, in words that say who has to act", async () => {
    const refusals: Array<[error: string, number: number | undefined, kind: TokenRefusal, words: RegExp]> = [
      ["invalid_grant", 70008, "token_refused", /ran out or was taken back\. Sign in with Microsoft again to connect this inbox\. \(AADSTS70008\)/],
      ["invalid_grant", 50173, "token_refused", /as it does when the password is changed\. Sign in with Microsoft again/],
      ["invalid_grant", 50055, "token_refused", /password has run out\. Sign in with Microsoft again/],
      ["interaction_required", 50076, "token_refused", /second step.*Sign in with Microsoft again/],
      ["consent_required", 65001, "token_refused", /hasn't allowed Usual Mail.*Sign in with Microsoft again/],
      ["login_required", undefined, "token_refused", /Sign in with Microsoft again to connect this inbox\. \(login_required\)/],
      ["invalid_grant", 90094, "admin_approval", /administrator of the organisation has to approve the app/],
      ["interaction_required", 50105, "admin_approval", /administrator of the organisation has to approve the app/],
      ["invalid_grant", 53003, "admin_approval", /sign-in rules.*Ask an administrator/],
      ["invalid_client", 7000215, "client_refused", /refused the app registration \(AADSTS7000215\).*secret/],
      ["invalid_client", 7000222, "client_refused", /which runs out/],
      ["unauthorized_client", 700016, "client_refused", /application id/],
      ["invalid_request", 90002, "client_refused", /tenant/],
    ];
    for (const [error, number, kind, words] of refusals) {
      const { fake, provider, clock } = setup();
      fake.tokens.refusal = { error, ...(number !== undefined && { number }), status: error === "invalid_client" ? 401 : 400 };
      for (const task of [() => provider.verify(), () => provider.sync(null), () => provider.send(outgoing())]) {
        const refused = await failure(task());
        assert.ok(refused instanceof MicrosoftTokenError, `${error} ${number}`);
        assert.equal(refused.name, SIGN_IN_REFUSED);
        assert.equal(refused.kind, kind);
        assert.match(refused.message, words);
        assertNoSecret(refused);
      }
      assert.deepEqual(clock.waits, [], "a refusal isn't tried again");
      // Nothing of Graph's was asked for without a sign-in.
      assert.ok(fake.requests.every(({ url }) => TOKENS.test(url)));
    }
  });

  it("a refusal nobody can explain isn't taken for one that needs a new sign-in", async () => {
    const { fake, provider } = setup();
    fake.tokens.refusal = { error: "invalid_scope", number: 70011 };
    const error = await failure(provider.verify());
    assert.notEqual(error.name, SIGN_IN_REFUSED);
    assert.match(error.message, /AADSTS70011/);
  });

  it("an access token Graph no longer takes is renewed once, for one request and for a batch's parts", async () => {
    const { fake, provider, deliver } = setup();
    const message = await deliver("Mail");
    const first = await provider.sync(null);
    fake.tokens.revokeAccess();
    fake.mailbox.setRead(message, true);
    const second = await provider.sync(first.cursor);
    assert.deepEqual(second.changed?.map(({ ref, seen }) => [ref, seen]), [[message.id, true]]);
    assert.equal(tokenRequests(fake.requests).length, 2);
    // Only the parts say so.
    fake.taken();
    fake.failNext(3, { status: 401, code: "InvalidAuthenticationToken", match: /messages\/delta/ });
    fake.mailbox.setRead(message, false);
    const third = await provider.sync(second.cursor);
    assert.deepEqual(third.changed?.map(({ seen }) => seen), [false]);
    assert.equal(tokenRequests(fake.requests).length, 1);
  });

  it("an access token refused right after it was renewed means a new sign-in", async () => {
    const { fake, provider } = setup();
    for (const match of [/^GET \/me\?/, /mailFolders\/inbox/]) {
      fake.failNext(5, { status: 401, code: "InvalidAuthenticationToken", match });
      const error = await failure(provider.verify());
      assert.equal(error.name, SIGN_IN_REFUSED);
      assert.match(error.message, /Sign in with Microsoft again/);
      fake.clearFaults();
    }
    fake.failNext(50, { status: 401, code: "InvalidAuthenticationToken", match: /childFolders|mailFolders\/\w+\?/ });
    assert.equal((await failure(provider.sync(null))).name, SIGN_IN_REFUSED);
  });

  it("a sign-in that wasn't given the mail scope says so and asks for a new one", async () => {
    const { fake, provider } = setup();
    fake.failNext(1, { status: 403, code: "ErrorAccessDenied", match: /mailFolders\/inbox/ });
    const error = await failure(provider.verify());
    assert.equal(error.name, SIGN_IN_REFUSED);
    assert.match(error.message, /doesn't let Usual Mail read the mailbox \(Mail\.ReadWrite\)/);
  });
});

describe("Outlook: the account", () => {
  it("answers the account's mail address, else the name it signs in with, in lower case", async () => {
    assert.deepEqual(await setup({ address: "Mia.Moss@Company.example" }).provider.verify(), { address: "mia.moss@company.example" });
    assert.deepEqual(await setup({ address: null, userPrincipalName: "Mia@Company.example" }).provider.verify(), { address: "mia@company.example" });
  });

  it("a guest's sign-in name is no address", async () => {
    const error = await failure(setup({ address: null, userPrincipalName: "mia_company.example#EXT#@other.example" }).provider.verify());
    assert.match(error.message, /doesn't say which mail address this account has/);
  });

  it("fails readably for an account without a mailbox", async () => {
    for (const code of ["MailboxNotEnabledForRESTAPI", "ResourceNotFound"]) {
      const { fake, provider } = setup({ noMailbox: true });
      if (code === "ResourceNotFound") fake.failNext(1, { status: 404, code, match: /mailFolders\/inbox/ });
      const error = await failure(provider.verify());
      assert.match(error.message, new RegExp(`Microsoft says ${ADDRESS} has no mailbox that Usual Mail can read`));
      assert.notEqual(error.name, SIGN_IN_REFUSED);
    }
  });

  it("offers only its own address to send from, with its name", async () => {
    assert.deepEqual(await setup({ displayName: "Mia Moss" }).provider.sendAddresses!(), [{ email: ADDRESS, name: "Mia Moss" }]);
    assert.deepEqual(await setup().provider.sendAddresses!(), [{ email: ADDRESS }]);
  });

  it("asks again after a failure instead of keeping it", async () => {
    const { fake, provider } = setup();
    fake.failNext(1, { status: 403, code: "Forbidden", match: /^GET \/me\?/ });
    await failure(provider.sendAddresses!());
    assert.deepEqual(await provider.sendAddresses!(), [{ email: ADDRESS }]);
  });

  it("refuses credentials that can't work, without repeating them", () => {
    const good = { clientId: "id", clientSecret: "client-secret-x", refreshToken: "refresh-secret-x" };
    for (const [credentials, words] of [
      [undefined, /need clientId/], [{ ...good, clientId: "" }, /need clientId/], [{ ...good, refreshToken: undefined }, /need refreshToken/],
      [{ ...good, clientSecret: 5 }, /clientSecret that isn't text/], [{ ...good, tenant: "evil.example/x?y=" }, /tenant that isn't/], [{ ...good, tenant: "../common" }, /tenant that isn't/],
    ] as const) {
      assert.throws(() => createOutlookProvider(credentials), (error: Error) => words.test(error.message) && !error.message.includes("secret-x"));
    }
    assert.equal(createOutlookProvider(good).connection().kind, "outlook");
  });
});

describe("Outlook: secrets", () => {
  it("none shows in the connection, in an error, in what an error holds, or in a log", async () => {
    const spoken: unknown[][] = [];
    const spies = (["log", "info", "warn", "error", "debug"] as const).map((name) => mock.method(console, name, (...said: unknown[]) => void spoken.push(said)));
    const written = [mock.method(process.stdout, "write"), mock.method(process.stderr, "write")];
    try {
      const kept: string[] = [];
      const { fake, provider, open, deliver } = setup({}, { onRefreshToken: (token) => void kept.push(token), maxRetries: 1 });
      await deliver("Mail");
      const first = await provider.sync(null);
      const errors: Error[] = [];
      const file = (size: number) => ({ filename: "a.bin", mimeType: "application/octet-stream", content: Buffer.alloc(size, 7) });
      // Only a file this large has an upload address, whose token is a secret too.
      const [small, large] = [file(100), file(3 * 1024 * 1024)];
      for (const fault of [{ status: 500 }, { status: 403, code: "ErrorAccessDenied" }, { drop: "before" as const }, { drop: "after" as const }, { drop: "never" as const }, { status: 401 }]) {
        for (const match of [/^GET \/me\?/, /\/me\/messages/, /delta/, /AttachmentSessions/, /login/, /\$batch/]) {
          fake.failNext(1000, { ...fault, match });
          const fresh = open();
          const files = [match.test("AttachmentSessions") ? large : small];
          for (const task of [() => fresh.verify(), () => fresh.sync(null), () => fresh.sync(first.cursor), () => fresh.send(outgoing({ files })), () => fresh.fetchThread!("x")]) {
            await task().catch((error: Error) => errors.push(error));
          }
          for (const result of await fresh.apply([{ op: "seen", ref: "AAx", seen: true }])) if (!result.ok) errors.push(new Error(result.error));
          fake.clearFaults();
        }
      }
      assert.ok(errors.length > 60, `${errors.length} errors were looked at`);
      for (const error of errors) assertNoSecret(error);
      assertNoSecret(provider.connection());
      assertNoSecret(first.cursor);
      assertNoSecret(provider);
      assert.ok(kept.length > 0 && kept.every((token) => token.startsWith("refresh-secret-")), "the only place it goes");
      assert.deepEqual(spoken, []);
      assert.ok(written.every((spy) => spy.mock.calls.every(({ arguments: [text] }) => !/-secret-/.test(String(text)))));
    } finally {
      for (const spy of [...spies, ...written]) spy.mock.restore();
    }
  });
});

/** Neither what is printed of a value nor anything it holds or causes names a token, a secret, an upload address or Microsoft's own words. */
function assertNoSecret(value: unknown): void {
  const shown = `${inspect(value, { depth: 12, showHidden: true })} ${value instanceof Error ? value.stack : JSON.stringify(value)}`;
  assert.doesNotMatch(shown, /-secret-|microsoft-words|authtoken|Bearer /);
}
