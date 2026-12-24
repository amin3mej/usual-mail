/** Sending through Outlook: a draft made from MIME, the files that don't fit into it, answers, and sends that go wrong. */
import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { SIGN_IN_REFUSED, type OutgoingFile } from "@usualmail/core";
import { syncAll, TINY_PNG, type FakeGraph, type FakeMessage, type GraphFault } from "../../src/testing/index.ts";
import type { FetchLike } from "../../src/web-api.ts";
import { ADDRESS, DAY, failure, held, HOUR, MINUTE, outgoing, setup } from "./setup.ts";

const MB = 1024 * 1024;
const UPLOAD = /^PUT https:\/\/outlook\.office\.com/;
const FILE = /^POST \/me\/messages\/.*\/attachments$/;
const SEND = /^POST \/me\/messages\/.*\/send$/;

/** A file whose bytes tell where in it they are, and which file it is. */
function file(filename: string, size: number, more: Partial<OutgoingFile> = {}): OutgoingFile {
  const content = Buffer.alloc(size, `${filename} `);
  for (let at = 0; at + 4 <= size; at += 65_536) content.writeUInt32BE(at, at);
  return { filename, mimeType: "application/octet-stream", content, ...more };
}

/** The one mail that was sent. */
function theOne(fake: FakeGraph): FakeMessage {
  assert.equal(fake.drafts.sent.length, 1, "exactly one mail went out");
  return fake.drafts.sent[0]!;
}

/** Each file went with the mail once, byte for byte. */
function assertFiles(sent: FakeMessage, files: readonly OutgoingFile[]): void {
  const there = sent.email.attachments.map(({ filename, content }) => ({ filename: filename!, content: Buffer.from(content as ArrayBuffer) }));
  assert.deepEqual(there.map(({ filename }) => filename).sort(), files.map(({ filename }) => filename).sort());
  for (const { filename, content } of files) assert.ok(there.find((one) => one.filename === filename)!.content.equals(content), `${filename} is whole`);
}

function drafts(fake: FakeGraph): FakeMessage[] {
  return fake.mailbox.in(fake.mailbox.known("drafts").id);
}

/** The requests that change something, without the messages' ids. */
function steps(fake: FakeGraph): string[] {
  return fake.taken()
    .filter(({ method, url }) => method !== "GET" && !url.startsWith("https://login"))
    .map(({ method, url }) => `${method} ${url.startsWith("https://") ? "upload" : url.replace(/\/messages\/.*==/, "/messages/{id}")}`);
}

/** A message for whoever reads the error: no address with a token, none of Microsoft's own words. */
function assertReadable(error: Error): void {
  assert.doesNotMatch(error.message, /microsoft-words|secret|https?:|fetch failed/);
}

describe("Outlook: sending", () => {
  it("makes a draft from the mail and sends it; it is known by the Message-ID Outlook gave it", async () => {
    const { fake, provider } = setup();
    const message = outgoing({
      to: [{ name: "Ann Example", email: "ann@people.example" }],
      cc: [{ email: "ben@people.example" }],
      bcc: [{ email: "boss@people.example" }],
      html: "<p>Here it is.</p>",
    });
    const result = await provider.send(message);
    assert.deepEqual(steps(fake), ["POST /me/messages", "POST /me/messages/{id}/send"]);
    const sent = theOne(fake);
    assert.deepEqual([sent.messageId, sent.folder, drafts(fake)], [`<${result.messageId}>`, fake.mailbox.known("sentitems").id, []]);
    assert.match(result.messageId, /@OUTLOOK\.EXAMPLE$/);
    const addresses = (list: FakeMessage["email"]["to"]) => list?.map(({ address }) => address);
    assert.deepEqual([addresses(sent.email.to), addresses(sent.email.cc), addresses(sent.email.bcc)], [["ann@people.example"], ["ben@people.example"], ["boss@people.example"]]);
    assert.deepEqual([result.content?.text?.trim(), result.content?.html, result.content?.attachments], ["Here it is.", "<p>Here it is.</p>", []]);

    const synced = held(await syncAll(provider, null), "The plan");
    assert.deepEqual([synced.outgoing, synced.seen, synced.messageId, synced.from.email], [true, true, result.messageId, ADDRESS]);
    assert.equal(synced.html, result.content?.html);
  });

  it("the copy a sync finds has the files the send named", async () => {
    const { fake, provider } = setup();
    const files = [file("Angebot März.pdf", 300_000, { mimeType: "application/pdf" }), file("notes.txt", 20, { mimeType: "text/plain; charset=utf-8" }), file("large.bin", 3 * MB + 5)];
    const result = await provider.send(outgoing({ files }));
    assertFiles(theOne(fake), files);
    const synced = held(await syncAll(provider, null), "The plan");
    const plain = (list: Array<{ filename: string; mimeType: string; size: number }>) => list.map(({ filename, mimeType, size }) => [filename, mimeType, size]).sort();
    assert.deepEqual(plain(synced.attachments), plain(result.content!.attachments));
  });
});

describe("Outlook: files", () => {
  it("small ones go with the mail in one request", async () => {
    const { fake, provider } = setup();
    const files = [file("one.bin", 900_000), file("two.bin", 900_000)];
    await provider.send(outgoing({ files }));
    assert.deepEqual(steps(fake), ["POST /me/messages", "POST /me/messages/{id}/send"]);
    assertFiles(theOne(fake), files);
  });

  it("what doesn't fit is added to the draft, the largest first, and the rest stays with the mail", async () => {
    const { fake, provider } = setup();
    const files = [file("a.bin", 800_000), file("b.bin", 1_500_000), file("c.bin", 1_000_000), file("d.bin", 700_000)];
    await provider.send(outgoing({ files }));
    const added = fake.taken().filter(({ method, url }) => method === "POST" && url.endsWith("/attachments")).map(({ body }) => (JSON.parse(body) as { name: string }).name);
    assert.deepEqual(added, ["b.bin", "c.bin"]);
    assertFiles(theOne(fake), files);
  });

  it("a large one is uploaded in pieces, in order, to an address that gets no token of ours; pictures stay in the text", async () => {
    const { fake, provider } = setup();
    const large = file("film.mp4", 7 * MB + 123, { mimeType: "video/mp4" });
    const picture: OutgoingFile = { filename: "logo.png", mimeType: "image/png", content: TINY_PNG, contentId: "logo@mail.example" };
    const small = file("small.bin", 1000);
    await provider.send(outgoing({ html: '<p>See <img src="cid:logo@mail.example"></p>', files: [large, picture, small] }));
    const requests = fake.taken();
    const pieces = requests.filter(({ method }) => method === "PUT");
    const size = large.content.byteLength;
    assert.deepEqual(pieces.map(({ headers }) => headers["content-range"]), [`bytes 0-${3 * MB - 1}/${size}`, `bytes ${3 * MB}-${6 * MB - 1}/${size}`, `bytes ${6 * MB}-${size - 1}/${size}`]);
    assert.ok(pieces.every(({ headers }) => headers.authorization === undefined));
    const session = JSON.parse(requests.find(({ url }) => url.endsWith("/createUploadSession"))!.body) as unknown;
    assert.deepEqual(session, { AttachmentItem: { attachmentType: "file", size, name: "film.mp4", contentType: "video/mp4" } });
    const sent = theOne(fake);
    assertFiles(sent, [large, picture, small]);
    assert.equal(sent.email.attachments.find(({ filename }) => filename === "logo.png")!.contentId, "<logo@mail.example>");
    assert.equal(requests.filter(({ url }) => url.endsWith("/attachments") && !url.includes("?")).length, 0, "the picture and the small file went with the mail");
  });

  it("a picture stays with the text that shows it while leaving out a smaller file makes room", async () => {
    const { fake, provider } = setup();
    const files = [file("drawing.png", 1_200_000, { mimeType: "image/png", contentId: "drawing@mail.example" }), file("table.bin", 1_000_000)];
    await provider.send(outgoing({ html: '<img src="cid:drawing@mail.example">', files }));
    const added = fake.taken().filter(({ method, url }) => method === "POST" && url.endsWith("/attachments")).map(({ body }) => (JSON.parse(body) as { name: string }).name);
    assert.deepEqual(added, ["table.bin"]);
    assertFiles(theOne(fake), files);
  });

  it("a picture too large to go with the mail is still one the text shows", async () => {
    const { fake, provider } = setup();
    const picture = file("poster.png", 3 * MB + 1, { mimeType: "image/png", contentId: "poster@mail.example" });
    await provider.send(outgoing({ html: '<img src="cid:poster@mail.example">', files: [picture] }));
    const [there] = theOne(fake).email.attachments;
    assert.deepEqual([there!.contentId, there!.disposition], ["<poster@mail.example>", "inline"]);
    assertFiles(theOne(fake), [picture]);
  });

  it("wherever Outlook draws the line between one request and an upload, the other way is taken", async () => {
    // Below ours: refused as too large for one request. Above it: refused as too small for an upload.
    for (const [uploadFrom, size] of [[2.4 * MB, 2_700_000], [3 * MB, 2_950_000]] as const) {
      const { fake, provider } = setup({ uploadFrom });
      const only = file("only.bin", size);
      await provider.send(outgoing({ files: [only] }));
      assertFiles(theOne(fake), [only]);
      assert.equal(fake.drafts.sessions, 0);
    }
  });

  it("one larger than Outlook takes is refused by its name before anything is made", async () => {
    const { fake, provider } = setup();
    const error = await failure(provider.send(outgoing({ files: [{ filename: "everything.zip", mimeType: "application/zip", content: new Uint8Array(150 * MB + 1) }] })));
    assert.match(error.message, /^This mail wasn't sent\. "everything\.zip" is larger than the 150 MB Outlook takes\.$/);
    assert.equal(fake.taken().length, 0);
  });
});

describe("Outlook: uploads that go wrong", () => {
  it("a piece is sent again, or the file begun anew, and it arrives whole and once", async () => {
    const faults: GraphFault[] = [{ drop: "before" }, { drop: "after" }, { drop: "never" }, { status: 503 }, { status: 429, retryAfter: 3 }, { status: 404, code: "ErrorItemNotFound" }];
    for (const fault of faults) {
      const { clock, fake, provider } = setup();
      const large = file("film.mp4", 6 * MB + 1);
      fake.before(UPLOAD, () => fake.failNext(1, { ...fault, match: UPLOAD }));
      await provider.send(outgoing({ files: [large] }));
      assertFiles(theOne(fake), [large]);
      assert.deepEqual([fake.drafts.sessions, drafts(fake)], [0, []], JSON.stringify(fault));
      if (fault.retryAfter) assert.ok(clock.waits.some((ms) => ms >= 3000));
    }
  });

  it("a small file whose answer is lost isn't added twice, and one that never arrived is added", async () => {
    // More files in the draft than one page of their list holds.
    const small = Array.from({ length: 12 }, (_, i) => file(`small ${i}.bin`, 1000));
    for (const drop of ["before", "after"] as const) {
      const { fake, provider } = setup();
      const files = [...small, file("larger.bin", 2_300_000)];
      fake.failNext(1, { match: FILE, drop });
      await provider.send(outgoing({ files }));
      assertFiles(theOne(fake), files);
    }
  });

  it("that never gets through leaves nothing: the draft is deleted, and why is said without the upload's address", async () => {
    for (const fault of [{ drop: "before" }, { status: 500 }, { status: 403, code: "ErrorAccessDenied" }] as const) {
      const { fake, provider } = setup();
      fake.failNext(99, { ...fault, match: UPLOAD });
      const error = await failure(provider.send(outgoing({ files: [file("film.mp4", 4 * MB)] })));
      assert.match(error.message, /^This mail wasn't sent\. /);
      assert.doesNotMatch(error.message, /Drafts/);
      assertReadable(error);
      assert.deepEqual([drafts(fake), fake.drafts.sent, fake.taken().filter(({ url }) => url.endsWith("/send"))], [[], [], []]);
      // Nothing of the failed mail shows up as mail of the mailbox.
      assert.equal((await syncAll(provider, null)).view.size, 0);
    }
  });

  it("a draft that can't be deleted either is named, so the person can", async () => {
    const { fake, provider } = setup();
    fake.failNext(99, { match: UPLOAD, status: 403, code: "ErrorAccessDenied" });
    fake.failNext(99, { match: /^DELETE \/me/, status: 403, code: "ErrorAccessDenied" });
    const error = await failure(provider.send(outgoing({ files: [file("film.mp4", 4 * MB)] })));
    assert.match(error.message, /^This mail wasn't sent\. .* A draft of it is still in Outlook's Drafts folder\.$/);
    assert.equal(drafts(fake).length, 1);
  });
});

describe("Outlook: a send that fails, or may have", () => {
  it("a draft Outlook refuses to make means nothing was sent, and nothing is left", async () => {
    const { fake, provider } = setup();
    fake.failNext(1, { match: /^POST \/me\/messages$/, status: 403, code: "ErrorAccessDenied" });
    const error = await failure(provider.send(outgoing()));
    assert.match(error.message, /^This mail wasn't sent\. .*ErrorAccessDenied/);
    assert.doesNotMatch(error.message, /Drafts/);
    assertReadable(error);
    assert.deepEqual([drafts(fake), fake.drafts.sent], [[], []]);
  });

  it("a draft that may have been made is said, as it can't be found again", async () => {
    for (const fault of [{ drop: "after" }, { drop: "before" }, { status: 502 }] as const) {
      const { fake, provider } = setup();
      fake.failNext(1, { ...fault, match: /^POST \/me\/messages$/ });
      const error = await failure(provider.send(outgoing()));
      assert.match(error.message, /^This mail wasn't sent\. .* A draft of it may be in Outlook's Drafts folder\.$/);
      assertReadable(error);
      assert.deepEqual([fake.drafts.sent, steps(fake)], [[], ["POST /me/messages"]], "it isn't made a second time");
    }
  });

  it("refused by Outlook, it says why and deletes the draft", async () => {
    const refusals = [
      ["ErrorSendAsDenied", /doesn't let this account send from that address/],
      ["ErrorMessageSizeExceeded", /larger than this mailbox may send/],
      ["ErrorQuotaExceeded", /mailbox is full/],
    ] as const;
    for (const [code, words] of refusals) {
      const { fake, provider } = setup();
      fake.failNext(1, { match: SEND, status: 403, code });
      const error = await failure(provider.send(outgoing()));
      assert.match(error.message, words);
      assert.match(error.message, /^This mail wasn't sent\. /);
      assertReadable(error);
      assert.deepEqual([drafts(fake), fake.drafts.sent], [[], []]);
      assert.equal(fake.taken().filter(({ url }) => url.endsWith("/send")).length, 1);
    }
  });

  it("sent although the answer was lost: the draft tells, and it is never sent a second time", async () => {
    for (const sentAfterMs of [0, 5000, 60_000]) {
      const { fake, provider } = setup({ sentAfterMs });
      fake.failNext(1, { match: SEND, drop: "after" });
      const result = await provider.send(outgoing());
      assert.equal(`<${result.messageId}>`, theOne(fake).messageId);
      assert.equal(fake.taken().filter(({ url }) => url.endsWith("/send")).length, 1);
    }
  });

  it("when even the draft doesn't tell, it says the mail may have gone out, and leaves the draft", async () => {
    for (const fault of [{ drop: "before" }, { status: 500 }, { status: 504 }] as const) {
      const { clock, fake, provider } = setup();
      fake.failNext(1, { ...fault, match: SEND });
      const error = await failure(provider.send(outgoing()));
      assert.equal(error.name, "SendUnsure");
      assert.match(error.message, /may have gone out\. Check the Sent folder before sending it again\.$/);
      assert.equal(drafts(fake).length, 1);
      assert.equal(fake.taken().filter(({ url }) => url.endsWith("/send")).length, 1);
      assert.ok(clock.waits.reduce((sum, ms) => sum + ms, 0) >= 14_000, "it gave Outlook some time");
    }
  });

  it("is tried again where Outlook can't have taken it: told to wait, or never reached", async () => {
    for (const fault of [{ status: 429, retryAfter: 4 }, { drop: "never" }] as const) {
      const { fake, provider } = setup();
      fake.failNext(1, { ...fault, match: SEND });
      await provider.send(outgoing());
      theOne(fake);
      assert.equal(fake.taken().filter(({ url }) => url.endsWith("/send")).length, 2);
    }
  });

  it("taken is taken, whatever else is in the answer", async () => {
    const { clock, fake, open } = setup();
    const odd: FetchLike = async (url, init) => {
      const response = await fake.fetch(url, init);
      return url.endsWith("/send") ? new Response("<html>Accepted</html>", { status: 202 }) : response;
    };
    const result = await open({ fetch: odd }).send(outgoing());
    assert.equal(`<${result.messageId}>`, theOne(fake).messageId);
    assert.deepEqual(clock.waits, [], "there is nothing to find out");
  });

  it("a sign-in Microsoft refuses stays that, so the server asks for a new one", async () => {
    const { fake, provider } = setup();
    fake.tokens.refusal = { error: "invalid_grant", number: 50173 };
    assert.equal((await failure(provider.send(outgoing()))).name, SIGN_IN_REFUSED);
    // In the middle, too: the draft was made, and can't be deleted without a sign-in.
    const later = setup();
    later.fake.before(FILE, () => {
      later.fake.tokens.revokeAccess();
      later.fake.tokens.refusal = { error: "invalid_grant", number: 50173 };
    });
    assert.equal((await failure(later.provider.send(outgoing({ files: [file("larger.bin", 2_300_000)] })))).name, SIGN_IN_REFUSED);
    assert.equal(later.fake.drafts.sent.length, 0);
  });
});

describe("Outlook: answers", () => {
  it("one is made from the mail it answers, so Outlook keeps it in that conversation", async () => {
    const { fake, provider, deliver } = setup();
    const original = await deliver("Lunch?", { age: HOUR });
    const state = await syncAll(provider, null);
    const { messageId, threadKey } = held(state, "Lunch?");
    fake.taken();
    const result = await provider.send(outgoing({ subject: "Re: Lunch?", inReplyTo: messageId!, references: [messageId!], threadKey }));
    assert.deepEqual(steps(fake), ["POST /me/messages/{id}/createReply", "POST /me/messages/{id}/send"]);
    const sent = theOne(fake);
    assert.deepEqual([sent.conversationId, sent.email.inReplyTo], [original.conversationId, `<${messageId}>`]);
    const after = await syncAll(provider, state);
    assert.deepEqual([held(after, "Re: Lunch?").threadKey, held(after, "Re: Lunch?").messageId], [threadKey, result.messageId]);
  });

  it("goes to exactly the people it names, under its own subject, whatever Outlook fills in", async () => {
    const { fake, provider, deliver } = setup({ prefillsReplies: true });
    await deliver("Lunch?", { age: HOUR });
    const { messageId, threadKey } = held(await syncAll(provider, null), "Lunch?");
    const people = { to: [{ name: "Zoë Example", email: "zoe@people.example" }], cc: [{ email: "ben@people.example" }], bcc: [{ email: "boss@people.example" }] };
    await provider.send(outgoing({ ...people, subject: "Mittagessen für alle", inReplyTo: messageId!, threadKey }));
    const { email } = theOne(fake);
    const plain = (list: typeof email.to) => list?.map(({ name, address }) => ({ ...(name && { name }), email: address }));
    assert.deepEqual([plain(email.to), plain(email.cc), plain(email.bcc), email.subject], [people.to, people.cc, people.bcc, "Mittagessen für alle"]);
  });

  it("the mail it names being gone, or in another conversation, the newest one of its own is taken", async () => {
    for (const named of ["gone", "elsewhere"]) {
      const { fake, provider, deliver } = setup();
      const gone = await deliver("Gone", { age: 3 * DAY });
      const { conversationId } = gone;
      await deliver("Older", { age: 2 * DAY, conversationId });
      const newest = await deliver("Newest", { age: DAY, conversationId });
      await deliver("A draft", { age: MINUTE, conversationId, folder: "drafts", isDraft: true });
      const elsewhere = await deliver("Elsewhere", { age: HOUR });
      fake.mailbox.remove(gone);
      await provider.send(outgoing({ inReplyTo: (named === "gone" ? gone : elsewhere).messageId.slice(1, -1), threadKey: conversationId }));
      assert.ok(fake.taken().some(({ url }) => url === `/me/messages/${newest.id}/createReply`), named);
      assert.equal(theOne(fake).conversationId, conversationId);
    }
  });

  it("with nothing left to answer, or Outlook unwilling, it goes out as a mail of its own", async () => {
    const { fake, provider, deliver } = setup();
    await provider.send(outgoing({ inReplyTo: "gone@people.example", threadKey: "AAQkGone=" }));
    const original = await deliver("Lunch?", { age: HOUR });
    fake.failNext(1, { match: /createReply$/, status: 400, code: "ErrorInvalidRequest" });
    await provider.send(outgoing({ inReplyTo: original.messageId.slice(1, -1), threadKey: original.conversationId }));
    assert.deepEqual([fake.drafts.sent.length, drafts(fake)], [2, []]);
  });
});
