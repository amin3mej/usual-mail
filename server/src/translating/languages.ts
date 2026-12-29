// The language a mail is translated into (docs/contract-translating.md, "Asking"): a language tag a client sends, as the
// server's own English name for it, so nothing a client writes reaches the model.

/** A language, and maybe its script and its region: "en", "pt-BR", "zh-Hant". */
const TAG = /^[a-z]{2,3}(?:-[a-z]{4})?(?:-(?:[a-z]{2}|\d{3}))?$/i;
/** Languages written from right to left. */
const RIGHT_TO_LEFT = new Set(["ar", "ckb", "dv", "fa", "he", "ps", "sd", "ug", "ur", "yi"]);

export interface Language {
  /** Its name in English: "German", "Brazilian Portuguese". */
  name: string;
  direction: "ltr" | "rtl";
}

/** The language a tag names, or null when it names none. */
export function languageOf(tag: string): Language | null {
  if (!TAG.test(tag)) return null;
  const name = new Intl.DisplayNames(["en"], { type: "language", fallback: "none" }).of(tag);
  return name ? { name, direction: RIGHT_TO_LEFT.has(tag.split("-")[0]!.toLowerCase()) ? "rtl" : "ltr" } : null;
}
