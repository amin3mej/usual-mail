/**
 * Outlook's messages that are too large to hold, or that Outlook doesn't write out as MIME: read from Graph's fields
 * with their files listed, stored as a smaller one would be. And attachments, from the MIME and from Graph.
 */
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { describe, it } from "node:test";
import type { ProviderMessage } from "@usualmail/core";
import { createGate, OUTLOOK_SMALL_MEMORY } from "../../src/outlook/index.ts";
import { TEXT_LEFT_OUT, TEXT_NOT_GIVEN } from "../../src/outlook/large.ts";
import { everyByte, messageWithAttachments, plainMessage, syncAll, TINY_PNG } from "../../src/testing/index.ts";
import { ADDRESS, failure, held, HOUR, setup, type Setup } from "./setup.ts";

const KB = 1024;
const footage = randomBytes(300 * KB);
const earlier = plainMessage({ from: "Cy <cy@people.example>", to: ADDRESS, subject: "Old notes", body: "Old notes." }).raw;

/** A newsletter with an inline picture, a large file, an attached message, and every header the rules read. */
const newsletter = messageWithAttachments({
  from: '"Müller, Ann" <ann@people.example>', to: `Me <${ADDRESS}>, bo@people.example`, subject: "Pläne – das Video",
  body: "Grüße aus Köln, <b>das Video</b> hängt an.<script>alert(1)</script>",
  headers: {
    Cc: "Cy <cy@people.example>", "Reply-To": "replies@people.example", "In-Reply-To": "<earlier@people.example>", References: "<first@people.example> <earlier@people.example>",
    "List-Id": "Plans <plans.people.example>", "List-Unsubscribe": "<https://people.example/leave>, <mailto:leave@people.example>",
    "List-Unsubscribe-Post": "List-Unsubscribe=One-Click", Precedence: "bulk", "Auto-Submitted": "auto-generated",
  },
}, [
  { filename: "logo.png", mimeType: "image/png", content: TINY_PNG, contentId: "logo@people.example" },
  { filename: "footage.bin", mimeType: "application/octet-stream", content: footage },
  { filename: "every byte.dat", mimeType: "application/x-thing", content: everyByte() },
  { filename: "old.eml", mimeType: "message/rfc822", content: Buffer.from(earlier) },
]).raw;

async function synced(at: Setup, options = {}): Promise<ProviderMessage> {
  const state = await syncAll(at.open(options), null);
  assert.equal(state.view.size, 1);
  return [...state.view.values()][0]!;
}

const bodies = (requests: ReturnType<Setup["fake"]["taken"]>) =>
  requests
    .map(({ url }) => url.replace(/^\/me\/messages\/.*?(?=\?|\/\$value$|\/attachments)/, "").replace(/\?.*/, "?"))
    .filter((url) => /^(\/\$value|\/attachments|\?)/.test(url));

describe("Outlook: a message over the limit", () => {
  it("is stored as a smaller one would be, with its files listed", async () => {
    const at = setup();
    await at.fake.deliver(newsletter, { links: ["Shared folder"] });
    const whole = await synced(at, { largeMessageBytes: Number.POSITIVE_INFINITY });
    at.fake.taken();
    const large = await synced(at, { largeMessageBytes: 64 * KB });
    // Its MIME up to the limit, its fields, its files; no file's bytes.
    assert.deepEqual(bodies(at.fake.taken()), ["/$value", "?", "/attachments?"]);
    const { attachments: listed, ...rest } = large;
    const { attachments, ...expected } = whole;
    assert.deepEqual(rest, expected);
    assert.deepEqual([rest.from, rest.cc], [{ name: "Müller, Ann", email: "ann@people.example" }, [{ name: "Cy", email: "cy@people.example" }]]);
    assert.deepEqual([rest.subject, rest.automated, rest.listId, rest.references.length], ["Pläne – das Video", true, "plans.people.example", 2]);
    assert.ok(rest.html?.includes("das Video") && !/script|alert/.test(rest.html), "its HTML is cleaned like any other");
    const shown = (list: typeof listed) => list.map(({ filename, mimeType, size, inline, contentId }) => [filename, mimeType, size, inline, contentId]);
    assert.deepEqual(shown(listed), shown(attachments));
    assert.deepEqual(listed.map(({ filename }) => filename), ["logo.png", "footage.bin", "every byte.dat", "old.eml"]);
    assert.ok(listed.every(({ id }) => id.startsWith("g.")));
  });

  it("lists every file, however many pages Outlook gives them in", async () => {
    const at = setup();
    const files = Array.from({ length: 23 }, (_, i) => ({ filename: `file ${i}.bin`, mimeType: "application/octet-stream", content: Buffer.alloc(4 * KB, i) }));
    await at.fake.deliver(messageWithAttachments({ from: "Ann <ann@people.example>", to: ADDRESS, subject: "Many files" }, files).raw);
    const { attachments } = await synced(at, { largeMessageBytes: 64 * KB });
    assert.deepEqual(attachments.map(({ filename }) => filename), files.map(({ filename }) => filename));
  });

  it("gives each file's bytes when asked, and none for a link to a file elsewhere", async () => {
    const at = setup();
    const { id: ref } = await at.fake.deliver(newsletter, { links: ["Shared folder"] });
    for (const largeMessageBytes of [64 * KB, 8 * KB * KB]) {
      const provider = at.open({ largeMessageBytes });
      const { attachments } = await synced(at, { largeMessageBytes });
      for (const [index, content] of [TINY_PNG, footage, everyByte()].entries()) {
        assert.ok(Buffer.from(await provider.fetchAttachment(ref, attachments[index]!.id)).equals(Buffer.from(content)), attachments[index]!.filename);
      }
      assert.match(Buffer.from(await provider.fetchAttachment(ref, attachments[3]!.id)).toString(), /Subject: Old notes/);
    }
  });

  it("is read no further than the limit", async () => {
    const at = setup();
    await at.deliver("Mail");
    let given = 0;
    const provider = at.open({
      largeMessageBytes: 100 * KB,
      fetch: async (url, init) => {
        const answer = await at.fake.fetch(url, init);
        if (!url.endsWith("/$value")) return answer;
        await answer.arrayBuffer();
        // 50 MB, made only as it is read.
        return new Response(new ReadableStream({
          pull(controller) {
            given += 16 * KB;
            if (given > 50 * KB * KB) controller.close();
            else controller.enqueue(new Uint8Array(16 * KB));
          },
        }));
      },
    });
    const state = await syncAll(provider, null);
    assert.equal(held(state, "Mail").text?.trim(), "Body of Mail");
    assert.ok(given <= 100 * KB + 3 * 16 * KB, `${given} bytes were read`);
  });

  it("whose text alone is over the limit says so, and keeps who, what about and which files", async () => {
    const at = setup();
    const story = { from: "Ann <ann@people.example>", to: ADDRESS, subject: "A long story", body: "word ".repeat(40 * KB) };
    await at.fake.deliver(messageWithAttachments(story, [{ filename: "a.bin", mimeType: "application/octet-stream", content: footage }]).raw);
    const message = await synced(at, { largeMessageBytes: 64 * KB });
    assert.equal(message.text, TEXT_LEFT_OUT);
    assert.deepEqual([message.subject, message.from.email], ["A long story", "ann@people.example"]);
    assert.deepEqual([message.to.map(({ email }) => email), message.attachments.map(({ size }) => size)], [[ADDRESS], [footage.length]]);
    assert.ok(message.messageId);
  });
});

describe("Outlook: a message Outlook doesn't give whole", () => {
  it("is read from its fields when Outlook can't write it out", async () => {
    for (const fault of [{ status: 500 }, { status: 504 }, { status: 400, code: "ErrorMimeContentConversionFailed" }]) {
      const at = setup();
      await at.fake.deliver(newsletter);
      const whole = await synced(at);
      at.fake.failNext(50, { ...fault, match: /\$value/ });
      const waited = at.clock.waits.length;
      const message = await synced(at);
      assert.deepEqual([message.text, message.html, message.references, message.attachments.length], [whole.text, whole.html, whole.references, 4]);
      assert.ok(at.clock.waits.length - waited <= 2, "it isn't tried for long, as there is another way");
    }
  });

  it("still syncs when its fields, or its files, aren't given either: what is missing is said", async () => {
    for (const [match, files] of [[/\$select=[^&]*body/, 4], [/\/attachments\?/, 0]] as const) {
      const at = setup();
      await at.fake.deliver(newsletter);
      at.fake.failNext(50, { status: 500, match: /\$value/ });
      at.fake.failNext(50, { status: 500, match });
      const message = await synced(at);
      assert.equal(message.text, TEXT_NOT_GIVEN);
      assert.deepEqual([message.subject, message.from.email, message.attachments.length], ["Pläne – das Video", "ann@people.example", files]);
    }
  });

  it("one that can't be read at all doesn't stop the others", async () => {
    for (const fault of [{ status: 400, code: "ErrorCorruptData" }, { status: 500, code: "ErrorInternalServerError" }]) {
      const at = setup();
      const odd = await at.deliver("Odd", { age: HOUR });
      await at.deliver("Fine");
      const own = odd.id.replace(/[/+]/g, "\\$&");
      at.fake.failNext(100, { status: 500, match: new RegExp(`${own}/(\\$value|attachments)`) });
      at.fake.failNext(100, { ...fault, match: new RegExp(`${own}\\?\\$select=id,subject`) });
      const state = await syncAll(at.provider, null);
      assert.equal(state.view.size, 2);
      assert.match(state.view.get(odd.id)!.subject, /couldn't be read/);
      assert.match(state.view.get(odd.id)!.text!, new RegExp(fault.code));
      assert.equal(held(state, "Fine").text?.trim(), "Body of Fine");
    }
  });

  it("Microsoft being busy, or down, is no refusal: the batch fails, and a later one has the message whole", async () => {
    const at = setup({}, { maxRetries: 1, largeMessageBytes: 64 * KB });
    await at.fake.deliver(newsletter);
    const whole = await synced(at);
    const parts = [/\$value/, /\$select=[^&]*body/, /\/attachments\?/];
    const faults = [429, 503, 509].flatMap((status) => parts.map((match) => ({ status, match })));
    for (const fault of [...faults, { status: 500, match: /^GET \/me\/messages\/[^?]/ }]) {
      at.fake.failNext(100, fault);
      await assert.rejects(at.open().sync(null), { name: "GraphError", status: fault.status }, `${fault.status} ${fault.match}`);
      at.fake.clearFaults();
    }
    assert.deepEqual(await synced(at), whole);
  });

  it("trouble of a moment is waited out, so nothing is missing for good", async () => {
    const at = setup({}, { largeMessageBytes: 64 * KB });
    await at.fake.deliver(newsletter);
    const whole = await synced(at);
    assert.equal(whole.attachments.length, 4);
    for (const from of [/\$value/, /\$select=[^&]*body/, /\/attachments\?/]) {
      at.fake.before(from, () => at.fake.failNext(8, { status: 502, match: /^GET \/me\/messages\/[^?]/ }));
      assert.deepEqual(await synced(at), whole, String(from));
    }
  });

  it("is left out when it is deleted while it is read", async () => {
    for (const match of [/\$select=[^&]*body/, /\/attachments\?/]) {
      const at = setup();
      const message = await at.fake.deliver(newsletter);
      at.fake.failNext(3, { status: 500, match: /\$value/ });
      at.fake.before(match, () => at.fake.mailbox.remove(message));
      const batch = await at.provider.sync(null);
      assert.deepEqual([batch.upserted, batch.progress], [[], { sent: 0, total: 0 }]);
    }
  });

  it("lists its files without their Content-ID when Outlook doesn't take the question for it", async () => {
    const at = setup();
    await at.fake.deliver(newsletter);
    at.fake.failNext(1, { status: 400, code: "BadRequest", match: /fileAttachment\/contentId/ });
    const { attachments } = await synced(at, { largeMessageBytes: 64 * KB });
    assert.deepEqual(attachments.map(({ inline, contentId }) => [inline, contentId]), Array.from({ length: 4 }, () => [false, undefined]));
  });

  it("a report of a mail that didn't arrive is automated either way", async () => {
    const at = setup();
    const lines = [
      "From: Mail Delivery <postmaster@people.example>", `To: ${ADDRESS}`, "Subject: Undeliverable", "Message-ID: <report@people.example>", "Date: Mon, 02 Mar 2026 08:00:00 +0000",
      'Content-Type: multipart/report; report-type=delivery-status; boundary="b"', "MIME-Version: 1.0", "", "--b", "Content-Type: text/plain", "", "It wasn't delivered.", "--b",
      "Content-Type: message/delivery-status", "", "Final-Recipient: rfc822; ann@people.example", "Action: failed", "--b--", "",
    ];
    await at.fake.deliver(lines.join("\r\n"));
    for (const largeMessageBytes of [Number.POSITIVE_INFINITY, 100]) assert.equal((await synced(at, { largeMessageBytes })).automated, true);
  });
});

describe("Outlook: attachments", () => {
  it("are found by their size when Outlook writes them in another order, and never mixed up", async () => {
    const files = [1000, 2000, 3000].map((size, i) => ({ filename: `${i}.bin`, mimeType: "application/octet-stream", content: Buffer.alloc(size, i + 1) }));
    const at = setup();
    const written = (order: number[]) => messageWithAttachments({ from: "ann@people.example", to: ADDRESS, subject: "Files", messageId: "files@people.example" }, order.map((i) => files[i]!)).raw;
    const { id: ref } = await at.fake.deliver(written([0, 1, 2]));
    const { attachments } = await synced(at);
    const message = at.fake.mailbox.find(ref)!;
    message.mime = Buffer.from(written([2, 0, 1]));
    for (const [i, { id }] of attachments.entries()) assert.ok(Buffer.from(await at.provider.fetchAttachment(ref, id)).equals(files[i]!.content));
    // Two of that size: nobody can say which one was meant.
    const same = { ...files[1]!, content: Buffer.alloc(3000, 9) };
    message.mime = Buffer.from(messageWithAttachments({ from: "ann@people.example", to: ADDRESS, subject: "Files" }, [same, files[2]!, files[0]!]).raw);
    assert.match((await failure(at.provider.fetchAttachment(ref, `2.${3000}`))).message, /no such attachment/);
  });

  it("say what is wrong when the message, the file or the id isn't there", async () => {
    const at = setup();
    const message = await at.fake.deliver(newsletter);
    const { attachments } = await synced(at, { largeMessageBytes: 64 * KB });
    for (const id of ["", "x", "9.10", "0.1.2", "-1.5", "g.", "../x"]) assert.match((await failure(at.provider.fetchAttachment(message.id, id))).message, /no such attachment/);
    assert.match((await failure(at.provider.fetchAttachment(message.id, "g.AAnothing"))).message, /no longer has this file/);
    at.fake.mailbox.remove(message);
    assert.match((await failure(at.provider.fetchAttachment(message.id, attachments[0]!.id))).message, /no longer has this file/);
    assert.match((await failure(at.provider.fetchAttachment(message.id, "0.70"))).message, /no longer has this message/);
  });
});

describe("Outlook: how much is held at once", () => {
  it("messages are read a few at a time, across all providers a host gives the same gate", async () => {
    for (const [options, most] of [[{}, 4], [OUTLOOK_SMALL_MEMORY, 2], [{ gate: createGate(1) }, 1]] as const) {
      const [one, two] = [setup({ latencyMs: 1 }), setup({ latencyMs: 1 })];
      let [reading, peak] = [0, 0];
      const open = (at: Setup) => at.open({
        ...options,
        fetch: async (url, init) => {
          if (!url.endsWith("/$value")) return at.fake.fetch(url, init);
          peak = Math.max(peak, ++reading);
          try {
            return await at.fake.fetch(url, init);
          } finally {
            reading--;
          }
        },
      });
      for (const at of [one, two]) for (let i = 0; i < 8; i++) await at.deliver(`Mail ${i}`);
      const shared = "gate" in options;
      const states = await Promise.all((shared ? [one, two] : [one]).map((at) => syncAll(open(at), null)));
      assert.ok(states.every(({ view }) => view.size === 8));
      assert.equal(peak, most);
    }
    assert.deepEqual(OUTLOOK_SMALL_MEMORY, { largeMessageBytes: 2 * KB * KB, messageConcurrency: 2 });
  });

  it("refuses limits that make no sense", () => {
    for (const options of [{ largeMessageBytes: 0 }, { largeMessageBytes: Number.NaN }, { messageConcurrency: 1.5 }, { gate: { slots: 3 } }]) {
      assert.throws(() => setup({}, options), /must be a positive|gate must come from createGate/);
    }
  });
});
