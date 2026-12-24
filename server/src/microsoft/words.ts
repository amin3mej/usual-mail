// What the server tells a person about signing in with Microsoft. Only its own sentences, a mailbox's address and
// Microsoft's number for a refusal; nothing else Microsoft wrote is repeated.

import type { MicrosoftSignInFailure } from "@usualmail/core";
import { code, type MicrosoftRefusal } from "./oauth.ts";

const NOTHING = "so nothing was connected";

export const words = {
  connected: (address: string) => `Outlook is connected: ${address}.`,
  reconnected: (address: string) => `${address} is reconnected, with its rules, history and settings.`,
  noRegistration:
    "This server has no Microsoft app registration yet. Give its application ID with the sign-in; making one is free and takes a few minutes (docs/microsoft-setup.md).",
  noRefreshToken: `Microsoft gave this server no lasting access to the mailbox, ${NOTHING}. Start again, and accept everything Microsoft lists.`,
  expired: `This sign-in took longer than ten minutes, ${NOTHING}. Start again.`,
  wrongAccount: (got: string, want: string) =>
    `You signed in as ${got}, but this inbox is ${want}, so nothing changed. Start again and choose ${want} at Microsoft.`,
  inboxRemoved: "The inbox being reconnected was removed while you were signing in, so nothing changed. Start again to connect it.",
  unreachable: `This server couldn't reach Microsoft to finish the sign-in, ${NOTHING}. Check the server's internet connection, then start again.`,
  mailboxError: (detail: string) => `You signed in, but the mailbox couldn't be opened, ${NOTHING}. ${detail}`,
  failed: `The sign-in with Microsoft couldn't be finished, ${NOTHING}. Start again.`,
  notThisSignIn: "That isn't the address Microsoft sends this sign-in to",
  claimed: "Credentials given by hand can't say they come from a sign-in with Microsoft. Sign in with Microsoft instead (POST /v1/microsoft/sign-ins)",
};

/** Refusals only an administrator of the person's organisation can lift: their approval, or their sign-in rules. */
const ADMINISTRATOR = new Set([50105, 53000, 53001, 53002, 53003, 53011, 90094, 90095]);
/** The app registration doesn't take this account: it is for other kinds of account, or for one organisation. */
const OTHER_ACCOUNTS = new Set([16000, 50020, 50194, 9002331, 9002332, 9002346]);
/** The redirect address stands under another platform than "Mobile and desktop applications", or nowhere. */
const REDIRECT = new Set([50011, 7000218, 9002326, 9002327]);
/** Microsoft doesn't know the registration, or it is turned off. */
const UNKNOWN = new Set([70001, 700016, 7000112, 90002]);

/**
 * What a refusal becomes. OAuth's word decides, as Microsoft asks; its number, which Microsoft may change, only picks
 * between causes a person mends in different places, and is named so it can be looked up.
 */
export function refused(refusal: MicrosoftRefusal): { failure: MicrosoftSignInFailure; message: string } {
  if (refusal.unreachable) return { failure: "microsoft_error", message: words.unreachable };
  const { error, number } = refusal;
  const named = `(${code(error, number)})`;
  const is = (numbers: Set<number>) => number !== null && numbers.has(number);
  if (is(ADMINISTRATOR) || error === "consent_required") {
    return {
      failure: "needs_admin",
      message: `This account's organisation lets Usual Mail in only once an administrator has allowed it, ${NOTHING}. Ask an administrator, then start again. ${named}`,
    };
  }
  if (is(OTHER_ACCOUNTS)) {
    return {
      failure: "client_refused",
      message: `The app registration doesn't take this account, ${NOTHING}. Sign in with an account it is for, or change its supported account types at Microsoft. ${named}`,
    };
  }
  if (is(REDIRECT)) {
    return {
      failure: "client_refused",
      message: `The app registration doesn't know the address Usual Mail is reached at, ${NOTHING}. On its Authentication page, add the redirect address under "Mobile and desktop applications". ${named}`,
    };
  }
  if (is(UNKNOWN) || error === "invalid_client" || error === "unauthorized_client") {
    return {
      failure: "client_refused",
      message: `Microsoft doesn't know this app registration, or it is turned off, ${NOTHING}. Check its application ID, and the directory if you gave one. ${named}`,
    };
  }
  if (error === "access_denied") {
    return {
      failure: "declined",
      message: `Usual Mail wasn't allowed to use this account, ${NOTHING}. Start again and accept what Microsoft lists. If Microsoft asked for an administrator's approval, an administrator of your organisation has to allow it first.`,
    };
  }
  return { failure: "microsoft_error", message: `Microsoft didn't finish the sign-in, ${NOTHING}. Start again. ${named}` };
}
