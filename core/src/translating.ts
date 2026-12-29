/**
 * A mail in the person's language, when they ask for it (docs/contract-translating.md; the owner's order of
 * 2026-12-29): the server's AI translates one message's words, and the server puts them back where they stood, so the
 * layout, pictures and links stay the sender's. Nothing is saved: an app shows the answer in the mail's place.
 */
import type { AiState } from "./ai.ts";
import type { Id } from "./domain.ts";

/** The language a mail is translated into when the ask names none. */
export const TRANSLATE_DEFAULT_LANGUAGE = "en";
/** The most of one message's words that are translated. What comes after stays as it was written. */
export const TRANSLATE_TEXT_LIMIT = 24_000;

export interface TranslateInput {
  /** The language to translate into, as a language tag: "en", "de", "pt-BR", "zh-Hant". Default: English. */
  language?: string;
}

export interface Translation {
  messageId: Id;
  /** The language asked for. */
  language: string;
  /**
   * The message's HTML in that language, as `Message.html` is served: cleaned, its pictures decided. Absent when the
   * message is shown as text, and when there is no translation.
   */
  html?: string;
  /** The message's text in that language, for a message shown as text (`Message.html` absent). */
  text?: string;
  /** Its subject in that language. */
  subject?: string;
  /** True: it is written in that language already, so there is nothing to show in its place. */
  already?: boolean;
  /** True: part of it stays as it was written: it is very long, or the service left some of it out. */
  partial?: boolean;
  /** How the service answered this ask: `working` when it did. Anything else, and `detail` says why. */
  ai: AiState;
  detail?: string;
}
