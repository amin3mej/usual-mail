/**
 * Connecting Outlook by signing in with Microsoft: an app opens Microsoft's sign-in and catches Microsoft's answer
 * itself, so the server needs no address Microsoft could send anyone to. The server keeps the sign-in's secrets,
 * trades the code for the token and keeps that. The behaviour and the safety rules are in docs/contract-sync.md
 * ("Connecting Outlook by signing in with Microsoft"); making an app registration is in docs/microsoft-setup.md.
 */
import type { Id, InboxIcon, IsoTime } from "./domain.ts";

/** What the server asks for: to stay signed in, the account's address, its mail (read, change and file), and sending. */
export const MICROSOFT_SCOPES = ["offline_access", "User.Read", "Mail.ReadWrite", "Mail.Send"] as const;

/** Whether this server can connect Outlook by signing in with Microsoft. Part of `GET /v1/info`. */
export interface MicrosoftSignInInfo {
  /**
   * True once the server has an app registration: the one a mailbox was last connected with. Until then a sign-in has
   * to bring one (`MicrosoftSignInInput.client`).
   */
  available: boolean;
}

/**
 * An app registration at Microsoft (Microsoft Entra ID): what Microsoft asks people to allow. It has no secret, since
 * the sign-in happens in an app on the person's own device (Microsoft's "public client").
 */
export interface MicrosoftClient {
  /** Microsoft's "Application (client) ID". */
  clientId: string;
  /**
   * Whose accounts sign in: `common` (work, school and personal ones), `organizations` (work and school),
   * `consumers` (personal), or one organisation's tenant id or domain. Default `common`.
   */
  tenant?: string;
}

/** Where Microsoft sends the person back: an address only the app that opened the sign-in catches. */
export function microsoftRedirectUri(clientId: string): string {
  return `msal${clientId}://auth`;
}

/** Starting a sign-in. Person only. */
export interface MicrosoftSignInInput {
  /** Reconnect this Outlook inbox in place, with the app registration it has. Without it, connect a new inbox. */
  inboxId?: Id;
  /** For a new inbox only. Default: the mailbox's address. */
  name?: string;
  /** For a new inbox only: "#RRGGBB". Default: the slate hat's colour. */
  color?: string;
  /** For a new inbox only. Default: the next of person, building and briefcase in turn, as when connecting. */
  icon?: InboxIcon;
  /** Sign in with this app registration. The server keeps it for the next sign-in once a mailbox is connected. */
  client?: MicrosoftClient;
}

/** A sign-in that was started: what to open, and what to wait for. */
export interface MicrosoftSignInStart {
  /** Finish it with `POST /v1/microsoft/sign-ins/:id/finish`. */
  id: Id;
  /** Open this in a browser window that hands the app the address Microsoft sends the person to at the end. */
  url: string;
  /** That address starts with this (`microsoftRedirectUri`). Its scheme is the app's to catch. */
  redirectUri: string;
  /** After this the sign-in can no longer be finished; start a new one. */
  expiresAt: IsoTime;
}

/** Finishing a sign-in: the whole address Microsoft sent the person back to, as it came. */
export interface MicrosoftSignInFinish {
  callback: string;
}

/**
 * Why a sign-in failed. `declined`: the person didn't allow it at Microsoft. `needs_admin`: their organisation lets
 * only an administrator allow it (`MicrosoftSignIn.adminUrl`). `client_refused`: Microsoft refused the app
 * registration, or how it is set up. `no_refresh_token`: Microsoft gave no lasting access. `expired`: not finished in
 * time. `wrong_account`: they signed in with another account than the inbox being reconnected. `cancelled`: the inbox
 * being reconnected was removed meanwhile. `microsoft_error`: Microsoft refused for another reason, or didn't answer.
 * `mailbox_error`: the mailbox didn't accept the new access.
 */
export type MicrosoftSignInFailure =
  | "declined"
  | "needs_admin"
  | "client_refused"
  | "no_refresh_token"
  | "expired"
  | "wrong_account"
  | "cancelled"
  | "microsoft_error"
  | "mailbox_error";
export const MICROSOFT_SIGN_IN_FAILURES = [
  "declined",
  "needs_admin",
  "client_refused",
  "no_refresh_token",
  "expired",
  "wrong_account",
  "cancelled",
  "microsoft_error",
  "mailbox_error",
] as const;

/** How a sign-in ended. */
export interface MicrosoftSignIn {
  state: "connected" | "failed";
  /** The inbox connected or reconnected; when it failed, the one that was to be reconnected. */
  inboxId?: Id;
  /** Once `connected`: true when an existing inbox was reconnected in place, false for a new inbox. */
  reconnected?: boolean;
  /** Once `failed`: why. */
  failure?: MicrosoftSignInFailure;
  /** What happened, in words a person can act on. */
  message: string;
  /**
   * With `needs_admin`, and with `declined`, which is also what Microsoft answers when a person can only ask their
   * administrator: a page where an administrator of the organisation allows the app for everyone there.
   */
  adminUrl?: string;
}
