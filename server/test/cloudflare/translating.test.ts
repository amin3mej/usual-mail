// Translating on Cloudflare (docs/contract-translating.md): the whole way in workerd, from a mail's HTML taken apart to
// the words of a stand-in for Anthropic's API back in their places, on the summarize job's model; no link, address or key
// in what is sent or answered.

import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import { Response as MiniflareResponse, type Request as MiniflareRequest } from "miniflare";
import { ADDRESS, connectGmail, startServer, until, type TestServer } from "./harness.ts";

const KEY = "sk-ant-test-key-1f5e9a7c3b2d4e6f8a0b";
const WORDS: Record<string, string> = {
  "Ihre Lieferung": "Your delivery", "Ihr Paket ist": "Your parcel is", "unterwegs": "on its way", "Fragen an": "Questions to",
};

interface Sent {
  model: string;
  messages: Array<{ content: string | Array<{ text?: string }> }>;
  output_config?: { format?: { schema?: { properties?: Record<string, unknown> } } };
}

let server: TestServer;
let token = "";
const asked: Sent[] = [];

/** Anthropic's API as far as the server uses it: the AI's jobs in a word each, a translation piece by piece. */
async function anthropic(request: MiniflareRequest): Promise<MiniflareResponse | undefined> {
  if (new URL(request.url).hostname !== "api.anthropic.com") return undefined;
  const body = await request.json() as Sent;
  const fields = Object.keys(body.output_config?.format?.schema?.properties ?? {});
  let text = fields.includes("result") ? '{"result":"notification"}' : fields.includes("works") ? '{"works":true}' : "A short line.";
  if (fields.includes("pieces")) {
    asked.push(body);
    const data = body.messages.flatMap(({ content }) => typeof content === "string" ? [content] : content.map((part) => part.text ?? "")).join("\n");
    const lines = data.split("\n").filter((line) => /^\{"(?:subject|line)"/.test(line)).map((line) => Object.values(JSON.parse(line) as object)[0]);
    const pieces = lines.flat().filter((part) => Array.isArray(part)) as Array<[number, string]>;
    text = JSON.stringify({ already: false, pieces: pieces.map(([id, words]) => ({ id, text: WORDS[words.trim()] ?? words })) });
  }
  return MiniflareResponse.json({
    id: "msg_1", type: "message", role: "assistant", model: body.model, content: [{ type: "text", text }], stop_reason: "end_turn", stop_sequence: null,
    usage: { input_tokens: 400, output_tokens: 60 },
  });
}

before(async () => {
  server = await startServer({ web: anthropic });
  token = (await server.pair()).token;
  await server.fake.deliver([
    "From: Paketdienst <info@paket.example>", `To: ${ADDRESS}`, "Subject: Ihre Lieferung", "Message-ID: <1@paket.example>",
    "Date: Mon, 28 Dec 2026 09:00:00 +0000", "MIME-Version: 1.0", "Content-Type: text/html; charset=utf-8", "",
    '<p>Ihr Paket ist <a href="https://paket.example/t/4471?key=1"><b>unterwegs</b></a>.</p><p>Fragen an hilfe@paket.example</p>', "",
  ].join("\r\n"));
  await connectGmail(server, token);
  await until("the first sync", async () => (await server.call("GET", "/v1/inboxes", undefined, token)).body[0]?.status === "ok");
});
after(() => server?.stop());

test("a mail's words are translated where they stand; its link and address stay on the server", async () => {
  const thread = await until("the mail", async () => (await server.call("GET", "/v1/search?q=Lieferung", undefined, token)).body.items?.[0]);
  const [message] = (await server.call("GET", `/v1/threads/${thread.id}`, undefined, token)).body.messages;
  const path = `/v1/messages/${message.id}/translate`;
  const without = await server.call("POST", path, undefined, token);
  assert.deepEqual([without.status, without.body.ai, without.body.html], [200, "not_set_up", undefined]);
  assert.equal(asked.length, 0);

  assert.equal((await server.call("PATCH", "/v1/ai", { credentials: { kind: "direct", provider: "anthropic", apiKey: KEY } }, token)).status, 200);
  const { status, body } = await server.call("POST", path, { language: "en" }, token);
  assert.equal(status, 200, JSON.stringify(body));
  assert.deepEqual([body.messageId, body.language, body.ai, body.subject, body.partial], [message.id, "en", "working", "Your delivery", undefined]);
  assert.match(body.html, /<p>Your parcel is <a href="https:\/\/paket\.example\/t\/4471\?key=1"[^>]*><b>on its way<\/b><\/a>\.<\/p><p>Questions to hilfe@paket\.example<\/p>/);
  assert.equal(asked.length, 1);
  assert.equal(asked[0]!.model, "claude-haiku-5-5");
  assert.doesNotMatch(JSON.stringify(asked), /paket\.example|4471|Paketdienst/);
});
