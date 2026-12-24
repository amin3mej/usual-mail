/**
 * @usualmail/mail/outlook: the Outlook provider alone, for a host that can't load the IMAP provider's packages, as
 * `@usualmail/mail/gmail` is for Gmail.
 */
export { createOutlookProvider, OUTLOOK_SMALL_MEMORY, type OutlookProviderOptions } from "./provider.ts";
export { MicrosoftTokenError, type TokenRefusal } from "./token.ts";
export { createGate, type MessageGate } from "../web-api.ts";
