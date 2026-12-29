// The fake models' translation (docs/contract-translating.md), for demo mode, the development-only switch and tests: the
// sample mail is English, so into English there is nothing to do, and into any other language each piece says which one it
// would be in. No model, no network.

import type { ObjectRequest } from "../ai/models.ts";
import type { SentLine } from "./pieces.ts";

export function guessTranslation(request: Pick<ObjectRequest, "instructions" | "data">): { already: boolean; pieces: Array<{ id: number; text: string }> } {
  const language = /^Translate this email into (.+) for the person who received it\.$/m.exec(request.instructions)?.[1] ?? "English";
  if (language === "English") return { already: true, pieces: [] };
  const items = request.data.split("\n").slice(1, -1).map((line) => JSON.parse(line) as { subject?: SentLine; line?: SentLine });
  const pieces = items.flatMap((item) => (item.subject ?? item.line ?? []).filter((part) => typeof part !== "string"));
  return { already: false, pieces: pieces.map(([id, text]) => ({ id, text: `(${language}) ${text}` })) };
}
