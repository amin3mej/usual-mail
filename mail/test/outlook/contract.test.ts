/** The shared provider contract, run against the Outlook provider talking to the fake of Microsoft Graph. */
import { createOutlookProvider } from "../../src/index.ts";
import { DEFAULT_NAMES } from "../../src/names.ts";
import { FakeGraph, providerContract } from "../../src/testing/index.ts";

providerContract("Outlook against the fake Graph", async () => {
  const address = "me@mail.example";
  const fake = new FakeGraph({ address });
  const provider = createOutlookProvider(fake.credentials, { fetch: fake.fetch });
  const named = (messageId: string) => {
    const message = fake.mailbox.findByMessageId(messageId);
    if (!message) throw new Error(`No message ${messageId} in the fake mailbox`);
    return message;
  };
  return {
    provider,
    address,
    deliver: async (raw) => {
      await fake.deliver(raw);
    },
    removeExternally: async (messageId) => fake.mailbox.remove(named(messageId)),
    loseSyncPlace: async () => fake.delta.expire(),
    // A rule of the mailbox: past the inbox into the archive, with a category, or into junk.
    deliverFiled: async (raw, to) => {
      if (to === "spam") await fake.deliver(raw, { folder: "junkemail" });
      else await fake.deliver(raw, { folder: "archive", categories: to === "archive" ? [] : [DEFAULT_NAMES[to]] });
      return true;
    },
    // "Not junk" in Outlook: back into the Inbox.
    takeOutOfSpam: async (messageId) => fake.mailbox.move(named(messageId), fake.mailbox.known("inbox").id),
    secrets: [fake.credentials.clientSecret!, fake.credentials.refreshToken],
    close: () => provider.close(),
  };
});
