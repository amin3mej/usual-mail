// Who a mail is from (docs/contract-sending.md, "Who a mail is from"): the addresses an inbox may send from, the name
// people see beside each, and which one a reply goes out from.

import { ServiceError, type Address, type InboxSending, type SendAddress } from "@usualmail/core";
import type { InboxRow, MessageRow } from "../db/index.ts";

type SendingRow = Pick<InboxRow, "name" | "address" | "provider" | "senderName" | "signature" | "sendAliases" | "mailboxAddresses">;

/** The name on mail from the inbox's own address that a person or the mailbox gave; null when only its label is known. */
export function knownName(row: SendingRow): string | null {
  const own = row.address.toLowerCase();
  return row.senderName ?? (row.mailboxAddresses?.find((a) => a.email.toLowerCase() === own)?.name?.trim() || null);
}

/** How an inbox sends, as `Inbox.sending` shows it: its own address first, then the others, each once. */
export function sendingOf(row: SendingRow): InboxSending {
  const own = row.address.toLowerCase();
  const known = row.mailboxAddresses ?? [];
  const ownName = knownName(row) ?? row.name;
  const addresses: SendAddress[] = [{ email: own, name: ownName, source: "inbox" }];
  const add = (address: Address, source: SendAddress["source"]) => {
    const email = address.email.toLowerCase();
    if (addresses.some((a) => a.email === email)) return;
    addresses.push({ email, name: address.name?.trim() || ownName, source });
  };
  for (const address of known) add(address, "mailbox");
  // Gmail puts the account's own address on mail from any address it hasn't confirmed, and Microsoft may do so with an
  // organisation's, so only what those mailboxes list themselves counts there.
  if (row.provider === "imap") for (const address of row.sendAliases) add(address, "person");
  return { addresses, name: row.senderName, signature: row.signature };
}

/** The address of an inbox by its email, as it goes on a mail; `invalid` when the inbox may not send from it. */
export function sendAddress(row: InboxRow, email: string | null | undefined): Address {
  const { addresses } = sendingOf(row);
  const found = email ? addresses.find((a) => a.email === email.toLowerCase()) : addresses[0]!;
  if (!found) {
    throw new ServiceError("invalid", `${row.address} can't send from ${email}. Choose one of this inbox's addresses.`);
  }
  return { name: found.name, email: found.email };
}

/** The address a reply goes out from: the first the answered mail was sent to that is this inbox's, else its own. */
export function replyFrom(row: InboxRow, answered: Pick<MessageRow, "to" | "cc" | "from" | "outgoing">): string {
  const own = new Set(sendingOf(row).addresses.map((a) => a.email));
  // Answering one's own mail (a second word to the same people) goes out as the first did.
  const wrote = answered.from.email.toLowerCase();
  if (answered.outgoing && own.has(wrote)) return wrote;
  const to = [...answered.to, ...answered.cc].map((a) => a.email.toLowerCase()).find((email) => own.has(email));
  return to ?? row.address.toLowerCase();
}
