/**
 * Where a message is, in Usual Mail's terms, and the categories it should carry. Outlook's categories are what Gmail's
 * labels are: a message has any number of them, beside the one folder it is in, and other apps show them. Ours have the
 * names Gmail's labels have; every other category is the person's and stays as it is.
 *
 * Categories are text on the message: writing one doesn't need it in the mailbox's own list of categories (which gives
 * them their colours, and which this sign-in may not change).
 */
import { FILED_CATEGORIES, STACKS, type FiledCategory, type ProviderPlacement, type Stack } from "@usualmail/core";
import type { Names } from "../names.ts";
import type { OutlookCursor } from "./cursor.ts";
import type { FolderBook, Role } from "./folders.ts";

/** What a message should be under: a `place` or `untrash`, apart from its folder. */
export interface WantedLabels {
  category: FiledCategory | null;
  screened: boolean;
  stack?: Stack;
  snoozed?: boolean;
  task?: boolean;
}

export function placementOf(role: Role, categories: readonly string[], names: Names): ProviderPlacement {
  const there = new Set(categories.map(plain));
  const has = (key: keyof Names) => there.has(plain(names[key]));
  const filed = FILED_CATEGORIES.filter(has);
  const placement: ProviderPlacement = {
    inInbox: role === "inbox",
    category: filed[0] ?? null,
    screened: has("screening"),
    stack: STACKS.find(has) ?? null,
    trashed: role === "trash",
    spam: role === "spam",
  };
  if (has("snoozed")) placement.snoozed = true;
  if (has("tasks")) placement.task = true;
  if (filed.length > 1) placement.categories = filed;
  return placement;
}

/**
 * What a folder means to this sync: what the cursor says of it, so that one with another part since is noticed when the
 * folders are read again, and its mail told anew then. Null for one that isn't synced.
 */
export async function roleIn({ book }: { book: FolderBook }, state: OutlookCursor, folder: string | undefined): Promise<Role | null> {
  if (folder === undefined) return null;
  return state.folders.find(({ id, old }) => id === folder && old === undefined)?.role ?? book.roleOf(folder);
}

/** The categories a message should carry, or null when it carries them already. The person's own keep their order. */
export function categoriesFor(existing: readonly string[], wanted: WantedLabels, names: Names): string[] | null {
  const keys: Array<keyof Names> = [];
  if (wanted.category) keys.push(wanted.category);
  if (wanted.screened) keys.push("screening");
  if (wanted.stack) keys.push(wanted.stack);
  if (wanted.snoozed) keys.push("snoozed");
  if (wanted.task) keys.push("tasks");
  const want = new Map(keys.map((key) => [plain(names[key]), names[key]]));
  const ours = new Set(Object.values(names).map(plain));
  const kept = existing.filter((name) => !ours.has(plain(name)) || want.has(plain(name)));
  const there = new Set(kept.map(plain));
  const added = [...want].filter(([name]) => !there.has(name)).map(([, name]) => name);
  return added.length || kept.length !== existing.length ? [...kept, ...added] : null;
}

/** Outlook takes two categories that differ only in their case for one. */
function plain(name: string): string {
  return name.trim().toLowerCase();
}
