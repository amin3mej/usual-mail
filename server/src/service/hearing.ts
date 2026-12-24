// Who is told of which change (`GET /v1/events`). A person's app hears of everything as it happens. An agent hears of
// the inboxes it may see at that moment, not when it began to listen, and nothing of a thread that is kept from it
// (docs/contract-agents.md, "Kept from agents").

import type { Caller, MailEvent } from "@usualmail/core";
import { canSee, isPerson, mayOpen } from "./access.ts";
import { note } from "./agent-log.ts";
import { agentNow } from "./agents.ts";
import type { ChangeNotifier } from "./changes.ts";
import type { Ctx } from "./context.ts";
import { countsFor, totalCounts } from "./counts.ts";
import { requireDraft } from "./drafts.ts";
import { getThread } from "./store.ts";

/** Calls back for every event the caller may see, until the function it answers with is called. */
export function hear(ctx: Ctx, caller: Caller, changes: ChangeNotifier, onEvent: (event: MailEvent) => void): () => void {
  if (caller.actor.kind === "agent") return agentHears(ctx, caller, caller.actor.agentId, changes, onEvent);
  return ctx.host.events.subscribe((event) => {
    if (!mayHear(ctx, caller, event)) return;
    if (event.type !== "counts.changed") return onEvent(event);
    // They go out for every inbox: only those there still are, and their sum.
    onEvent({ type: "counts.changed", counts: totalCounts(event.counts.inboxes.filter((entry) => canSee(ctx, caller, entry.inboxId)), event.counts.version) });
  });
}

/** Each event is looked up as its turn comes, one after the other, so they arrive in the order they happened. */
function agentHears(ctx: Ctx, caller: Caller, agentId: string, changes: ChangeNotifier, onEvent: (event: MailEvent) => void): () => void {
  let open = true;
  /** The inboxes it has had while it listens: one that is removed is gone from its own by the time it hears so. */
  const had = new Set(caller.inboxIds);
  // Noted before it hears anything; what isn't noted isn't handed out.
  let turn: Promise<void> = note(ctx, caller, { kind: "followed" }).catch((error) => {
    open = false;
    ctx.host.log.error("Couldn't note that an agent listens to changes, so it hears none", error);
  });
  ctx.background(turn);
  const stop = ctx.host.events.subscribe((event) => {
    turn = turn.then(async () => {
      const now = open ? await agentNow(ctx, agentId) : null;
      if (!now) return;
      const told = event.type === "inbox.removed" ? (had.has(event.inboxId) ? event : null) : await forAgent(ctx, now, event, changes);
      for (const id of now.inboxIds ?? []) had.add(id);
      if (open && told) onEvent(told);
    }).catch((error) => ctx.host.log.error("Couldn't tell an agent of a change", error));
    ctx.background(turn);
  });
  return () => {
    open = false;
    stop();
  };
}

/** The event as an agent may hear it, or null. */
async function forAgent(ctx: Ctx, caller: Caller, event: MailEvent, changes: ChangeNotifier): Promise<MailEvent | null> {
  if (!mayHear(ctx, caller, event)) return null;
  switch (event.type) {
    case "counts.changed": {
      // The event's are people's: an agent's leave out what is kept from it.
      const last = changes.lastCounts();
      return last && { type: "counts.changed", counts: countsFor(ctx, caller, last.counts, last.version) };
    }
    case "thread.changed":
      // It may have seen the thread before it was kept from it.
      return event.thread.keptFromAgents ? { type: "thread.removed", threadId: event.thread.id, inboxId: event.thread.inboxId } : event;
    case "action.recorded": {
      const thread = await getThread(ctx, event.record.threadId);
      return thread && mayOpen(caller, thread) ? event : null;
    }
    case "draft.changed":
      return (await requireDraft(ctx, caller, event.draft.id).catch(() => null)) ? event : null;
    default:
      return event;
  }
}

function mayHear(ctx: Ctx, caller: Caller, event: MailEvent): boolean {
  switch (event.type) {
    case "counts.changed":
    case "ai.status.changed":
      return true;
    case "ai.settings.changed":
    case "code.changed":
      return isPerson(caller);
    case "alert.raised":
      return isPerson(caller) && canSee(ctx, caller, event.alert.inboxId);
    case "alert.sender.changed":
    case "sender.changed":
      return isPerson(caller) && canSee(ctx, caller, event.inboxId);
    case "unsubscribe.changed":
      return isPerson(caller) && canSee(ctx, caller, event.unsubscribe.inboxId);
    case "inbox.changed":
      return canSee(ctx, caller, event.inbox.id);
    case "inbox.removed":
      return isPerson(caller) || (caller.inboxIds?.includes(event.inboxId) ?? false);
    case "thread.changed":
      return canSee(ctx, caller, event.thread.inboxId);
    case "action.recorded":
      return canSee(ctx, caller, event.record.inboxId);
    case "draft.changed":
      return canSee(ctx, caller, event.draft.inboxId);
    case "rule.changed":
      return canSee(ctx, caller, event.rule.inboxId);
    case "thread.removed":
    case "draft.removed":
    case "rule.removed":
    case "triage.pending":
      return canSee(ctx, caller, event.inboxId);
    case "brief.ready":
      return isPerson(caller) || (ctx.briefInboxes.get(event.briefId)?.some((id) => canSee(ctx, caller, id)) ?? false);
  }
}
