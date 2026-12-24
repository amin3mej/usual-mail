/**
 * Messages to look at once more. A folder's list of changes says nothing of a message that came and went between two
 * readings of it. Usually nobody missed anything then, but a message can have been reported from there all the same: by
 * a listing of the window, or because the folder it left said so and it was looked up. If it is deleted or moved on
 * before its folder's changes are read again, nothing may ever tell. So such messages are noted with where they were
 * reported from, and looked up after a tour of all folders that began later, unless their folder told of them by then.
 */
import { GraphError, GraphUnreachable, isOk, messageUrl, queryOf, refusalOf } from "./client.ts";
import { Mark, type Note, type OutlookCursor } from "./cursor.ts";
import type { Role } from "./folders.ts";
import type { SyncContext } from "./listing.ts";
import { STATE_FIELDS, type GraphMessage } from "./messages.ts";
import { roleIn } from "./placement.ts";
import { secondsOf } from "./time.ts";

/** The most messages noted, the latest ones: ids are long, and the cursor is written with nearly every sync. */
const CHECK_KEPT = 200;

export function isBin(role: Role | null): boolean {
  return role === "trash" || role === "spam";
}

/** Whether a message was last reported from a bin and noted then, so the server may not have taken it. */
export function notedInBin(state: OutlookCursor, id: string): boolean {
  return Boolean(state.check?.some((note) => note.id === id && isBin(note.role)));
}

/** Notes a message reported from a folder of that part; `during` a tour of the folders it waits for the end of the next one. */
export function noteForCheck(state: OutlookCursor, id: string, role: Role, during: boolean): void {
  forget(state, id);
  state.check = [...(state.check ?? []), { id, role, ...(during && { during: true as const }) }].slice(-CHECK_KEPT);
}

/** Its folder told of it itself, so it tells what becomes of it too. */
export function forget(state: OutlookCursor, id: string): void {
  keepNotes(state, (state.check ?? []).filter((note) => note.id !== id));
}

function keepNotes(state: OutlookCursor, notes: Note[]): void {
  if (notes.length) state.check = notes;
  else delete state.check;
}

/**
 * Looks at the noted messages after a tour that began at `began`. One that is gone, or isn't where it was reported from,
 * is put among those the next call takes up (`carried`): the folder it is in may never say that it came.
 */
export async function checkAgain(context: SyncContext, state: OutlookCursor, began: number): Promise<void> {
  const noted = state.check ?? [];
  const ready = noted.filter(({ during }) => !during);
  let kept: Note[] = noted.filter(({ during }) => during).map(({ id, role }) => ({ id, role }));
  try {
    const answers = await context.client.batch(ready.map(({ id }) => ({
      method: "GET", url: messageUrl(id) + queryOf({ $select: `${STATE_FIELDS},lastModifiedDateTime` }),
    })));
    const found: string[] = [];
    for (const [index, note] of ready.entries()) {
      const answer = answers[index]!;
      const message = isOk(answer) ? answer.body as GraphMessage : undefined;
      const marked = `${isBin(note.role) ? Mark.whole : ""}${note.id}`;
      if (!message && refusalOf(answer) !== "gone") {
        // Once more at the next visit, as any message Outlook refuses.
        found.push(Mark.tried + marked);
        continue;
      }
      const role = await roleIn(context, state, message?.parentFolderId);
      if (role !== note.role) found.push(marked);
      // Changed since the tour began, maybe moved to a folder already read by then: once more after the next one.
      if (role !== null && (secondsOf(message!.lastModifiedDateTime) ?? 0) >= began) kept.push({ id: note.id, role });
    }
    if (found.length) state.carried = [...(state.carried ?? []), ...found];
  } catch (error) {
    // The changes this visit found don't wait for it: it is done after the next tour instead.
    if (!(error instanceof GraphError || error instanceof GraphUnreachable)) throw error;
    kept = noted;
  }
  keepNotes(state, kept);
}
