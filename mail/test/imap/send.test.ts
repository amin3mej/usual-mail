/**
 * What is said of a mail given to an SMTP server that breaks off, refuses it, or refuses some of the people it goes to:
 * "it didn't go" only where that is certain, since that is what a person sends again after.
 */
import assert from "node:assert/strict";
import { createServer, type AddressInfo, type Socket } from "node:net";
import { describe, it } from "node:test";
import type { OutgoingMessage, SendResult } from "@usualmail/core";
import { DEFAULT_TIMEOUTS } from "../../src/imap/connection.ts";
import { sendImap } from "../../src/imap/send.ts";
import { DEFAULT_NAMES } from "../../src/names.ts";

const ME = "me@mail.example";
const MAIL: OutgoingMessage = {
  from: { email: ME }, to: [{ email: "ann@people.example" }, { email: "bob@people.example" }], cc: [], bcc: [],
  subject: "The plan", text: "Here it is.\n".repeat(20_000),
};

/** What the server does with a command or, after the whole message, with "."; nothing means the usual answer. */
type Answer = (command: string, socket: Socket) => string | "drop" | "silence" | undefined;

/** Sends the mail to a server that answers so; `got` says whether it had the whole message. */
async function send(answer: Answer, greeting: string[] = ["250-sink", "250 AUTH PLAIN"]): Promise<{ got: boolean; result?: SendResult; error?: Error }> {
  let got = false;
  const server = createServer((socket) => {
    let message = false;
    let recipients = 0;
    let waiting = "";
    const say = (line: string, usual: string): boolean => {
      const said = answer(line, socket);
      if (said === "drop") socket.destroy();
      else if (said !== "silence") socket.write(`${said ?? usual}\r\n`);
      return said === undefined;
    };
    socket.on("error", () => {});
    socket.write("220 sink ESMTP\r\n");
    socket.on("data", (chunk) => {
      waiting += chunk.toString("latin1");
      for (;;) {
        const end = message ? waiting.indexOf("\r\n.\r\n") : waiting.indexOf("\r\n");
        if (end < 0 || socket.destroyed) return;
        const line = waiting.slice(0, end);
        waiting = waiting.slice(end + (message ? 5 : 2));
        if (message) {
          message = false;
          got = true;
          say(".", "250 taken");
        } else if (/^EHLO/i.test(line)) say(line, greeting.join("\r\n"));
        else if (/^AUTH/i.test(line)) say(line, "235 ok");
        else if (/^DATA/i.test(line)) {
          if (recipients) message = say(line, "354 go on");
          else socket.write("503 nobody to send it to\r\n");
        } else if (/^RCPT/i.test(line)) recipients += Number(say(line, "250 ok"));
        else say(line, "250 ok");
      }
    });
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const smtp = { host: "127.0.0.1", port: (server.address() as AddressInfo).port, secure: false, user: ME, password: "x" };
  // With `saveSent: false` the IMAP side is never asked.
  const imap = undefined as never;
  try {
    return { result: await sendImap(imap, smtp, MAIL, DEFAULT_NAMES, { saveSent: false, timeouts: { ...DEFAULT_TIMEOUTS, socketMs: 400 } }), got };
  } catch (error) {
    return { error: error as Error, got };
  } finally {
    server.close();
  }
}

const at = (command: RegExp, said: ReturnType<Answer>): Answer => (line) => (command.test(line) ? said : undefined);

describe("IMAP inboxes: a mail given to an SMTP server", () => {
  for (const greeting of [["250-sink", "250 AUTH PLAIN"], ["250-sink", "250-PIPELINING", "250 AUTH PLAIN"]]) {
    const how = greeting.length > 2 ? ", commands sent together" : "";

    it(`may have gone out when the connection breaks off or falls silent after it${how}`, async () => {
      for (const said of ["drop", "silence"] as const) {
        const { got, error } = await send(at(/^\.$/, said), greeting);
        assert.equal(got, true);
        assert.equal(error?.name, "SendUnsure", String(error));
        assert.match(error!.message, /^The connection to the SMTP server at 127\.0\.0\.1 broke off while sending, so this mail may have gone out\. Check the Sent folder/);
      }
    });

    it(`didn't go when the connection broke off before it, or the server refused it${how}`, async () => {
      for (const [answer, words] of [
        [at(/^AUTH/, "drop"), /closed/i],
        [at(/^MAIL/, "drop"), /closed/i],
        [at(/^RCPT/, "drop"), /closed/i],
        [at(/^RCPT/, "silence"), /timeout/i],
        [at(/^RCPT/, "550 No such user here"), /all recipients were rejected/],
        [at(/^DATA/, "451 Not now"), /Not now/],
        [at(/^\.$/, "552 Too large"), /552 Too large/],
        [at(/^\.$/, "421 Closing"), /421 Closing/],
      ] as const) {
        const { error } = await send(answer, greeting);
        assert.equal(error?.name, "Error", `${words}: ${error}`);
        assert.match(error!.message, /^The SMTP server at 127\.0\.0\.1 didn't take the message: /);
        assert.match(error!.message, words);
      }
    });

    it(`names whom the server refused when it took it for the others${how}`, async () => {
      const { result } = await send(at(/^RCPT TO:<bob/, "550 No such user here"), greeting);
      assert.equal(result?.note, "Sent, but not to bob@people.example: 550 No such user here");
      assert.equal((await send(() => undefined, greeting)).result?.note, undefined);
    });
  }
});
