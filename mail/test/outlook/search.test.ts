/** Searching the mailbox itself (docs/contract-search.md): the query in Outlook's search language, what is judged here, pages, conversations. */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import type { MailProvider, ProviderSearchHit, ProviderSearchQuery } from "@usualmail/core";
import { outlookQuery } from "../../src/outlook/search.ts";
import { messageWithAttachments, type FakeMessage } from "../../src/testing/index.ts";
import { ADDRESS, DAY, failure, HOUR, MINUTE, setup, subjects } from "./setup.ts";

const NOTHING: ProviderSearchQuery = { words: [], phrases: [], exclude: [] };

function query(more: Partial<ProviderSearchQuery>): ProviderSearchQuery {
  return { ...NOTHING, ...more };
}

/** Every page of a search, one after the other. */
async function searchAll(provider: MailProvider, wanted: Partial<ProviderSearchQuery>, limit = 50): Promise<{ hits: ProviderSearchHit[]; pages: number }> {
  const hits: ProviderSearchHit[] = [];
  let page: string | undefined;
  for (let pages = 1; pages < 50; pages++) {
    const answer = await provider.search!(query(wanted), { limit, ...(page !== undefined && { page }) });
    assert.ok(answer.hits.length <= limit);
    hits.push(...answer.hits);
    page = answer.next;
    if (page === undefined) return { hits, pages };
  }
  throw new Error("The search doesn't end");
}

async function found(provider: MailProvider, wanted: Partial<ProviderSearchQuery>): Promise<string[]> {
  return subjects((await searchAll(provider, wanted)).hits);
}

describe("Outlook: a search in its search language", () => {
  it("writes every AND out, and what to leave out last", () => {
    assert.equal(
      outlookQuery({
        words: ["tulips", "c++"], phrases: ["arrive on friday"], exclude: ["spam", "two words"], from: "Anna Schmidt", to: "me@acme.example",
        subject: "weekly report", hasAttachment: true, after: "2026-11-01T00:00:00Z", before: "2026-11-02T00:00:00Z",
        unread: true, categories: ["receipt"], screened: true, archived: true,
      }),
      'tulips AND "c++" AND "arrive on friday" AND from:"Anna Schmidt" AND recipients:"me@acme.example" AND subject:weekly AND subject:report AND hasAttachments:true ' +
        'AND received>=2026-10-31 AND received<=2026-11-03 NOT spam NOT "two words"',
    );
  });

  it("nothing a person writes becomes an operator or ends a phrase", () => {
    assert.equal(outlookQuery(query({ words: ["and", "NOT", "near", 'a"b', "back\\slash", "from:ann", "(x"] })), '"and" AND "NOT" AND "near" AND "a b" AND "back slash" AND "from:ann" AND "(x"');
    assert.equal(outlookQuery(query({ phrases: ['say "hello" to'], subject: 'x" OR subject:y' })), '"say  hello  to" AND subject:x AND subject:"OR" AND subject:"subject:y"');
  });

  it("what it has no words for is left to be judged here", () => {
    assert.equal(outlookQuery(query({ unread: true, categories: ["receipt"], screened: true, archived: true, after: "2026-11-01T00:00:00Z" })), undefined);
    assert.equal(outlookQuery(query({ words: ["!!!", ""], phrases: ["  "] })), undefined);
    assert.equal(outlookQuery(query({ exclude: ["spam"] })), "NOT spam");
  });
});

describe("Outlook: what a search finds", () => {
  it("words anywhere, all of them in the subject where that is asked, and nothing left out by name", async () => {
    const { provider, deliver } = setup();
    await deliver("Weekly report", { age: 3 * HOUR, body: "Tulips arrive on Friday." });
    await deliver("Weekly plan", { age: 2 * HOUR, body: "The report on tulips." });
    await deliver("Annual report", { age: HOUR, body: "No flowers." });
    assert.deepEqual(await found(provider, { words: ["tulips"] }), ["Weekly plan", "Weekly report"]);
    assert.deepEqual(await found(provider, { subject: "weekly report" }), ["Weekly report"]);
    assert.deepEqual(await found(provider, { words: ["report"], exclude: ["tulips"] }), ["Annual report"]);
    assert.deepEqual(await found(provider, { phrases: ["arrive on friday"] }), ["Weekly report"]);
  });

  it("by who sent it and everyone it went to, copies too", async () => {
    const { provider, deliver } = setup();
    await deliver("To Ben", { age: 2 * HOUR, to: "Ben Example <ben@people.example>" });
    await deliver("Copied", { age: HOUR, to: "zoe@people.example", headers: { Cc: "ben@people.example" } });
    await deliver("From Ben", { from: "Ben Example <ben@people.example>" });
    assert.deepEqual(await found(provider, { to: "ben@people.example" }), ["Copied", "To Ben"]);
    assert.deepEqual(await found(provider, { from: "Ben Example" }), ["From Ben"]);
  });

  it("times to the second, whichever way the search goes", async () => {
    const { clock, provider, deliver } = setup();
    for (const minutes of [0, 1, 2, 3]) await deliver(`Note ${minutes}`, { age: minutes * MINUTE });
    const at = (minutes: number) => new Date(clock.now() - minutes * MINUTE).toISOString();
    for (const words of [["note"], []]) {
      assert.deepEqual(await found(provider, { words, after: at(2), before: at(0) }), ["Note 1", "Note 2"], words.join());
      assert.deepEqual(await found(provider, { words, after: at(1) }), ["Note 0", "Note 1"]);
      assert.deepEqual(await found(provider, { words, before: at(2) }), ["Note 3"]);
    }
  });

  it("read or not, our categories, Screening, archived and files, with words and without", async () => {
    const { clock, fake, provider, deliver } = setup();
    await deliver("Note one", { age: 5 * HOUR, isRead: true });
    await deliver("Note two", { age: 4 * HOUR, categories: ["Usual Mail/Receipts"] });
    await deliver("Note three", { age: 3 * HOUR, categories: ["usual mail/invoices", "Red category"], folder: "archive" });
    await deliver("Note four", { age: 2 * HOUR, categories: ["Usual Mail/Screening"], isRead: true });
    const file = { filename: "plan.txt", mimeType: "text/plain", content: Buffer.from("The plan") };
    const { raw } = messageWithAttachments({ from: "Ann Example <ann@people.example>", to: ADDRESS, subject: "Note five", date: new Date(clock.now()) }, [file]);
    await fake.deliver(raw);
    for (const words of [["note"], []]) {
      const say = `with ${words.length} words`;
      assert.deepEqual(await found(provider, { words, unread: true }), ["Note five", "Note three", "Note two"], say);
      assert.deepEqual(await found(provider, { words, unread: false }), ["Note four", "Note one"], say);
      assert.deepEqual(await found(provider, { words, categories: ["receipt", "invoice"] }), ["Note three", "Note two"], say);
      assert.deepEqual(await found(provider, { words, screened: true }), ["Note four"], say);
      assert.deepEqual(await found(provider, { words, archived: true }), ["Note three"], say);
      assert.deepEqual(await found(provider, { words, hasAttachment: true }), ["Note five"], say);
      assert.deepEqual(await found(provider, { words, hasAttachment: false, unread: true }), ["Note three", "Note two"], say);
    }
  });

  it("never junk, deleted mail, drafts, or mail in folders that aren't synced", async () => {
    const { fake, provider, deliver } = setup();
    const history = fake.mailbox.known("conversationhistory").id;
    for (const folder of ["junkemail", "deleteditems", history]) await deliver(`Note in ${folder}`, { folder });
    await deliver("Note as a draft", { folder: "drafts", isDraft: true });
    await deliver("Note that counts", { folder: "sentitems", isRead: true });
    for (const words of [["note"], []]) assert.deepEqual(await found(provider, { words }), ["Note that counts"]);
  });

  it("only reads", async () => {
    const { fake, provider, deliver } = setup();
    const { conversationId } = await deliver("Note");
    await provider.search!(query({ words: ["note"] }), { limit: 10 });
    await provider.fetchThread!(conversationId);
    assert.ok(fake.taken().filter(({ url }) => !url.startsWith("https://login")).every(({ method, url }) => method === "GET" || url === "/$batch"));
  });
});

describe("Outlook: conversations in a search", () => {
  it("one hit for each: named by its first mail, from whoever wrote last, with how much of it there is", async () => {
    const { provider, deliver } = setup();
    const { conversationId } = await deliver("Lunch?", { age: 5 * HOUR, folder: "archive", body: "Tulips?" });
    await deliver("Re: Lunch?", { age: 4 * HOUR, conversationId, folder: "sentitems", from: `Me <${ADDRESS}>`, body: "Tulips!" });
    await deliver("Re: Lunch?", { age: 3 * HOUR, conversationId, from: "Zoe Example <zoe@people.example>", body: "Fine." });
    await deliver("Re: Lunch?", { age: HOUR, conversationId, folder: "deleteditems", body: "Tulips, deleted." });
    await deliver("Another", { age: 2 * HOUR, body: "Tulips" });
    const { hits } = await searchAll(provider, { words: ["tulips"] });
    assert.deepEqual(hits.map(({ subject, messageCount, inInbox }) => [subject, messageCount, inInbox]), [["Another", 1, true], ["Lunch?", 3, true]]);
    assert.deepEqual([hits[1]!.threadKey, hits[1]!.from], [conversationId, { name: "Zoe Example", email: "zoe@people.example" }]);
    assert.equal(hits[1]!.snippet, "Tulips!");
  });

  it("come once, over as many pages as it takes, also when mail arrives in between", async () => {
    const { clock, provider, deliver } = setup();
    const threads: FakeMessage[] = [];
    for (let i = 0; i < 9; i++) threads.push(await deliver(`Note ${i}`, { age: (20 + i) * HOUR }));
    for (let i = 0; i < 9; i++) await deliver(`Re: Note ${i}`, { age: (2 + i) * HOUR, conversationId: threads[i]!.conversationId, body: "note" });
    const names = Array.from({ length: 9 }, (_, i) => `Note ${i}`);
    for (const words of [["note"], []]) {
      for (const limit of [1, 2, 4]) assert.deepEqual(subjects((await searchAll(provider, { words }, limit)).hits), names);
    }
    const first = await provider.search!(query({ words: ["note"] }), { limit: 4 });
    clock.pass(MINUTE);
    await deliver("Re: Note 1", { conversationId: threads[1]!.conversationId, body: "note" });
    const second = await provider.search!(query({ words: ["note"] }), { limit: 50, page: first.next! });
    const both = subjects([...first.hits, ...second.hits]);
    assert.deepEqual([both.length, new Set(both).size], [9, 9]);
  });

  it("few among much mail: a call reads only so far, and the next goes on from there", async () => {
    const { fake, provider, deliver } = setup();
    for (let i = 0; i < 430; i++) await deliver(`In the inbox ${i}`, { age: (i + 1) * MINUTE });
    await deliver("Filed long ago", { age: 100 * DAY, folder: "archive" });
    fake.taken();
    const first = await provider.search!(query({ archived: true }), { limit: 10 });
    assert.deepEqual(first.hits, []);
    assert.ok(first.next !== undefined);
    assert.ok(fake.taken().length <= 25);
    assert.deepEqual(subjects((await provider.search!(query({ archived: true }), { limit: 10, page: first.next })).hits), ["Filed long ago"]);
  });

  it("a page token names a page of a search and nothing else of the mailbox", async () => {
    const { fake, provider, deliver } = setup();
    await deliver("Note");
    await provider.verify();
    fake.taken();
    const token = (...place: unknown[]) => Buffer.from(JSON.stringify(place)).toString("base64url");
    const bad = [
      "", "nonsense", token("/me/mailFolders?$top=5", 0, ""), token("https://elsewhere.example/me/messages?$top=5", 0, ""), token("/me/messages/../../users?$top=5", 0, ""),
      token("/me/messages?$top=5", -1, ""), token("/me/messages?$top=5", "0", ""), token("/me/messages?$top=5", 0, "short"), token("/me/messages?$top=5#x", 0, ""),
    ];
    for (const page of bad) assert.match((await failure(provider.search!(query({ words: ["note"] }), { limit: 5, page }))).message, /This page of the search can't be read/, page);
    assert.equal(fake.taken().length, 0);
  });
});

describe("Outlook: opening a conversation the server doesn't hold", () => {
  it("reads it whole, oldest first, without junk, deleted mail and drafts", async () => {
    const { provider, deliver } = setup();
    const first = await deliver("Lunch?", { age: 5 * HOUR, folder: "archive" });
    const { conversationId } = first;
    const messageId = first.messageId.slice(1, -1);
    // Two in the same second: the answer comes after what it answers.
    const second = { age: 3 * HOUR, conversationId };
    await deliver("Re: Re: Lunch?", { ...second, references: [messageId, "answer@people.example"], inReplyTo: "answer@people.example" });
    await deliver("Re: Lunch?", { ...second, references: [messageId], inReplyTo: messageId, folder: "sentitems" });
    for (const folder of ["junkemail", "deleteditems"]) await deliver(`Left out: ${folder}`, { age: HOUR, conversationId, folder });
    await deliver("Left out: a draft", { conversationId, folder: "drafts", isDraft: true });
    const messages = await provider.fetchThread!(conversationId);
    assert.deepEqual(
      messages.map(({ subject, outgoing, threadKey }) => [subject, outgoing, threadKey === conversationId]),
      [["Lunch?", false, true], ["Re: Lunch?", true, true], ["Re: Re: Lunch?", false, true]],
    );
    assert.match(messages[0]!.text!, /Body of Lunch\?/);
  });

  it("a long one, over several pages", async () => {
    const { provider, deliver } = setup();
    const { conversationId } = await deliver("Mail 0", { age: 121 * MINUTE });
    for (let i = 1; i <= 120; i++) await deliver(`Mail ${i}`, { age: (121 - i) * MINUTE, conversationId });
    assert.deepEqual(subjects(await provider.fetchThread!(conversationId)), Array.from({ length: 121 }, (_, i) => `Mail ${i}`));
  });

  it("one that isn't there has no messages, and a name with quotes in it asks for nothing else", async () => {
    const { provider, deliver } = setup();
    await deliver("Private");
    assert.deepEqual(await provider.fetchThread!("AAQkGone="), []);
    assert.deepEqual(await provider.fetchThread!("x' or conversationId ne '"), []);
  });
});
