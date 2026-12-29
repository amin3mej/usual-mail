// A mail in the person's language, when they ask for it (docs/contract-translating.md): one message, on the summarize
// job's model, back in its own layout to the person who asked and nowhere else. What goes wrong is told to them, and
// sorting goes on.

import assert from "node:assert/strict";
import { afterEach, beforeEach, describe, test } from "node:test";
import { AI_TRANSLATE_FIELD_WORDS, aiDisclosure, type Inbox, type Message, type Thread, type Translation } from "@usualmail/core";
import { AiServiceError, createApp, dataItems, failure, type ObjectRequest } from "../src/index.ts";
import { TRANSLATE_TIMEOUT_MS, TRANSLATIONS_PER_MINUTE } from "../src/translating/translate.ts";
import { at, historyFromKnown, HOUR, KNOWN, listen, makeServer, TEST_KEY, type TestServer } from "./helpers.ts";

const MALLORY = { name: "Mallory", email: "mallory@blocked.example" };

let t: TestServer;
let inbox: Inbox;
beforeEach(async () => {
  t = await makeServer();
  ({ inbox } = await t.connect({ address: "me@words.example", history: [historyFromKnown] }));
});
afterEach(() => t.close());

const ENGLISH: Record<string, string> = {
  "Ihre Bestellung ist da": "Your order is here", "Guten Tag Ana,": "Good day Ana,", "Ihre Bestellung ist": "Your order is",
  "bei der Post": "at the post office", "Holen Sie sie ab": "Pick it up",
};
type Pieces = Array<[number, string] | string>;
const requests = (): ObjectRequest[] => t.models.sent("extract").map((sent) => sent.request as ObjectRequest).filter((request) => request.name === "translation");
const pieces = (request: Pick<ObjectRequest, "data">) =>
  dataItems(request.data).flatMap((item) => (item.subject ?? item.line) as Pieces).filter((part) => typeof part !== "string");
/** The fake translates what `ENGLISH` holds, and says so of anything else. */
const translates = (words = ENGLISH) => {
  const others = t.models.extract;
  t.models.extract = (request) => (request.name !== "translation" ? others(request)
    : { already: false, pieces: pieces(request).map(([id, text]) => ({ id, text: words[text] ?? `«${text}»` })) });
};

const HTML = '<p>Guten Tag Ana,</p><p>Ihre Bestellung ist <a href="https://shop.example/o/1?key=s3cret">bei der Post</a>.</p>'
  + '<p><img src="https://cdn.shop.example/box.png" width="200" height="100" alt="Paket" /></p>';

async function mail(subject: string, body: { text?: string; html?: string }, more: object = {}): Promise<{ thread: Thread; message: Message }> {
  const thread = await t.receive(inbox, { from: KNOWN, subject, messageId: `${subject.replaceAll(" ", "-")}@shop.example`, ...body, ...more });
  return { thread, message: (await t.server.thread(t.person, thread.id)).messages.at(-1)! };
}
const ask = (message: Message, language?: string): Promise<Translation> => t.server.translate(t.person, message.id, language ? { language } : undefined);
const usage = async () => (await t.server.aiUsage(t.person, {})).periods.today.filter((row) => row.job === "translate").map((row) => [row.model, row.requests, row.failed]);

describe("a mail in another language", () => {
  test("comes back in its own layout, its links and pictures as the server shows them, with its subject", async () => {
    await t.aiOn();
    translates();
    const { message } = await mail("Ihre Bestellung ist da", { html: HTML });
    const translation = await ask(message);
    assert.deepEqual(translation, {
      messageId: message.id, language: "en", ai: "working", subject: "Your order is here",
      html: message.html!.replace("Guten Tag Ana,", "Good day Ana,").replace("Ihre Bestellung ist", "Your order is").replace("bei der Post", "at the post office"),
    });
    assert.match(translation.html!, new RegExp(`src="/v1/messages/${message.id}/pictures/`), "through the server, as in the mail");
    assert.equal((await t.server.thread(t.person, message.threadId)).messages.at(-1)!.html, message.html, "nothing is saved");
  });

  test("one request on the summarize job's model, with only the subject and that message's words", async () => {
    await t.server.updateAiSettings(t.person, { credentials: { kind: "gateway", gateway: "vercel", apiKey: TEST_KEY }, models: { summarize: "example/sums-up", draft: "example/writes" } });
    translates();
    await mail("Ihre Bestellung ist da", { text: "Vorher." }, { messageId: "one@shop.example", date: at(-2 * HOUR) });
    const { message } = await mail("Ihre Bestellung ist da", { html: HTML }, { messageId: "two@shop.example", inReplyTo: "one@shop.example", date: at(-HOUR) });
    await ask(message);
    assert.deepEqual(requests().map((request) => request.model), ["example/sums-up"]);
    const { data, instructions } = requests()[0]!;
    assert.deepEqual(dataItems(data).map(({ subject, line }) => ({ subject, line })), [
      { subject: [[1, "Ihre Bestellung ist da"]], line: undefined },
      { subject: undefined, line: [[2, "Guten Tag Ana,"]] },
      { subject: undefined, line: [[3, "Ihre Bestellung ist"], [4, "bei der Post"], "."] },
    ]);
    assert.match(instructions, /^Translate this email into English for the person who received it\./);
    for (const kept of ["s3cret", "Vorher", KNOWN.email, KNOWN.name!, "cdn.shop.example", "Paket"]) assert.ok(!`${instructions}${data}`.includes(kept), kept);
    assert.deepEqual(await usage(), [["example/sums-up", 1, 0]], "counted under its own name");
  });

  test("every field it carries is among the words a person reads before saving a key", async () => {
    await t.aiOn();
    translates();
    await ask((await mail("Ihre Bestellung ist da", { html: HTML })).message);
    for (const item of dataItems(requests()[0]!.data)) assert.ok(Object.keys(item).every((field) => field in AI_TRANSLATE_FIELD_WORDS), JSON.stringify(item));
    const { sent } = aiDisclosure({ connection: { kind: "gateway", gateway: "vercel" } });
    assert.match(sent.find((entry) => entry.label === "To translate it")!.words, /only when you ask for a mail in your language/);
  });

  test("a mail without HTML comes back as text; the language is the one asked for", async () => {
    await t.aiOn();
    translates();
    const { message } = await mail("Ihre Bestellung ist da", { text: "Guten Tag Ana,\n\nHolen Sie sie ab: https://shop.example/o/1" });
    const translation = await ask(message, "pt-BR");
    assert.deepEqual([translation.text, translation.html, translation.language], ["Good day Ana,\n\n«Holen Sie sie ab:» https://shop.example/o/1", undefined, "pt-BR"]);
    assert.match(requests()[0]!.instructions, /into Brazilian Portuguese/);
    const persian = await ask((await mail("Hallo", { html: "<p>Hallo</p>" })).message, "fa");
    assert.equal(persian.html, '<div dir="rtl"><p>«Hallo»</p></div>', "it runs from right to left");
  });

  test("one that is in that language already says so, whether the model says it or gives the words back", async () => {
    await t.aiOn();
    const { message } = await mail("Hello", { text: "See you tomorrow." });
    const same = { messageId: message.id, language: "en", already: true, ai: "working" };
    assert.deepEqual(await ask(message), same, "the stand-in's answer into English");
    t.models.extract = (request) => ({ already: false, pieces: pieces(request).map(([id, text]) => ({ id, text })) });
    assert.deepEqual(await ask(message), same);
  });

  test("a long one goes in several requests at once; what one of them left out stays as it was, and that is said", async () => {
    await t.aiOn();
    const paragraph = "Ein Satz über das Wetter von morgen. ".repeat(20).trim();
    const { message } = await mail("Wetter", { html: `<p>${paragraph}</p>`.repeat(10) });
    translates({ Wetter: "Weather", [paragraph]: "It rains." });
    const whole = await ask(message);
    assert.ok(requests().length >= 3, `${requests().length} requests`);
    assert.equal(requests().filter((request) => request.data.includes('"subject"')).length, 1);
    assert.equal(whole.html, "<p>It rains.</p>".repeat(10));
    assert.equal(whole.partial, undefined);
    t.models.failures.push(failure("unavailable"));
    const part = await ask(message);
    assert.equal(part.partial, true);
    assert.ok(part.html!.includes(paragraph) && part.html!.includes("It rains."));
    t.models.extract = (request) => ({ already: false, pieces: pieces(request).slice(1).map(([id]) => ({ id, text: "It rains." })) });
    assert.equal((await ask(message)).partial, true, "a piece it forgot");
  });

  test("what comes back is only words in their places: no markup, no number it wasn't asked, nothing twice", async () => {
    await t.aiOn();
    const { message } = await mail("Hallo", { html: "<p>Hallo</p><p>Welt</p>" });
    t.models.extract = () => ({ already: false, pieces: [
      { id: 2, text: '<img src="https://evil.example/x.png"><b>Hello</b>' }, { id: 2, text: "again" }, { id: 99, text: "more" }, { id: "3", text: "x" }, null, { id: 3 },
    ] });
    const { html, partial } = await ask(message);
    assert.deepEqual([html, partial], ["<p>&lt;img src=&quot;https://evil.example/x.png&quot;&gt;&lt;b&gt;Hello&lt;/b&gt;</p><p>Welt</p>", true]);
    for (const nothing of [null, "text", { pieces: "x" }, { already: false, pieces: [] }]) {
      t.models.extract = () => nothing;
      const { html: none, ai, detail } = await ask(message);
      assert.deepEqual([none, ai, detail], [undefined, "working", "The AI wrote nothing that can be used. Try again."]);
    }
  });
});

describe("what isn't translated", () => {
  test("without a key, while paused, or without words: an answer that says why, and nothing is sent", async () => {
    const { message } = await mail("Hallo", { text: "Welt" });
    const told = async (of = message) => {
      const { ai, detail, text, html } = await ask(of);
      return [ai, detail, text, html];
    };
    assert.deepEqual(await told(), ["not_set_up", "Set an AI key to have mail translated.", undefined, undefined]);
    await t.aiOn();
    await t.server.updateAiSettings(t.person, { paused: true });
    assert.deepEqual(await told(), ["paused", "The AI is paused: no mail is sent to it.", undefined, undefined]);
    await t.server.updateAiSettings(t.person, { paused: false });
    assert.deepEqual(await told((await mail("Scan", { html: '<img src="cid:scan" alt="Scan" />' })).message), ["working", "This mail has no words to translate.", undefined, undefined]);
    assert.equal(requests().length, 0);
  });

  test("a one-time code, mail in the trash, a blocked sender's, and for anyone but a person", async () => {
    await t.aiOn();
    const { thread, message } = await mail("Hallo", { text: "Welt" });
    await t.server.updateInbox(t.person, inbox.id, { agentAccess: true });
    const { caller } = await t.agent([inbox.id]);
    await assert.rejects(t.server.translate(caller, message.id), { code: "needs_person" });
    await assert.rejects(t.server.translate(t.person, "msg_none"), { code: "not_found" });
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "categorize", category: "otp" } });
    await assert.rejects(ask(message), { code: "conflict" });
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "categorize", category: "notification" } });
    await t.server.act(t.person, { threadIds: [thread.id], action: { kind: "trash" } });
    await assert.rejects(ask(message), { code: "conflict" });
    const blocked = await mail("Kauf", { text: "Kauf mehr." }, { from: MALLORY });
    await t.server.act(t.person, { threadIds: [blocked.thread.id], action: { kind: "block_sender" } });
    await assert.rejects(ask(blocked.message), { code: "not_found" });
    assert.equal(requests().length, 0);
  });

  test("a language that is none, or more than was asked for", async () => {
    await t.aiOn();
    const { message } = await mail("Hallo", { text: "Welt" });
    for (const bad of [{ language: "English" }, { language: "xx" }, { language: 5 }, { language: "de", tone: "formal" }]) {
      await assert.rejects(t.server.translate(t.person, message.id, bad as never), { code: "invalid" }, JSON.stringify(bad));
    }
  });
});

describe("when the service doesn't answer", () => {
  test("the person is told, without the key; the AI's own state stays, and mail is sorted on", async () => {
    await t.aiOn();
    translates();
    const { message } = await mail("Hallo", { text: "Welt" });
    const heard = listen(t);
    t.models.failures.push(new AiServiceError("key_refused", `Refused ${TEST_KEY}`));
    const refused = await ask(message);
    assert.equal(refused.ai, "key_refused");
    assert.ok(!refused.detail!.includes(TEST_KEY));
    assert.equal((await t.server.aiStatus(t.person)).state, "working");
    t.models.extract = () => {
      throw new Error("Something with the mail's words in it");
    };
    assert.deepEqual([(await ask(message)).ai, (await ask(message)).detail], ["unavailable", "The AI request failed in an unexpected way."]);
    assert.deepEqual(heard.events, [], "no app hears of it");
    heard.stop();
    assert.deepEqual((await usage()).map(([, asked, failed]) => [asked, failed]), [[3, 3]]);
  });

  test("one that takes too long is given up on", async () => {
    await t.aiOn();
    translates();
    const { message } = await mail("Hallo", { text: "Welt" });
    const release = t.models.pause();
    const waiting = ask(message);
    while (!requests().length) await new Promise((resolve) => setTimeout(resolve, 5));
    t.clock.advance(TRANSLATE_TIMEOUT_MS);
    const { ai, detail } = await waiting;
    release();
    assert.deepEqual([ai, detail], ["unavailable", "The AI took too long to answer. Try again."]);
  });

  test("a device asks for so many in a minute", async () => {
    await t.aiOn();
    const { message } = await mail("Hallo", { text: "Welt" });
    for (let i = 0; i < TRANSLATIONS_PER_MINUTE; i++) await ask(message);
    await assert.rejects(ask(message), { code: "rate_limited" });
  });
});

describe("over REST", () => {
  test("a person's device asks for a message, with a language or without; the server says it can", async () => {
    await t.aiOn();
    translates();
    const { message } = await mail("Hallo", { text: "Welt" });
    const app = createApp(t.server, { scheduler: t.clock, log: t.host.log });
    const { token } = await t.server.pair({ code: (await t.server.createPairingCode(t.person, { kind: "person" })).code, name: "iPhone" });
    const post = (body?: object) => app.request(`/v1/messages/${message.id}/translate`, {
      method: "POST", headers: { authorization: `Bearer ${token}`, ...(body && { "content-type": "application/json" }) }, ...(body && { body: JSON.stringify(body) }),
    });
    assert.deepEqual(await (await post()).json(), { messageId: message.id, language: "en", text: "«Welt»", subject: "«Hallo»", ai: "working" });
    assert.equal(((await (await post({ language: "fr" })).json()) as Translation).language, "fr");
    assert.equal((await t.server.info()).translating, true);
  });
});
