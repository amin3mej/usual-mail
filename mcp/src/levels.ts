/** What this agent may do (docs/contract-agents.md): which tools it is offered, and what its instructions say. */
import type { AgentLevel, Caller, Id } from "@usualmail/core";

/** What it may do in at least one of its inboxes. The server checks every call against that inbox's own level. */
export interface May {
  draft: boolean;
  act: boolean;
}

/** Its level in an inbox. Without one it acts, as the server has it for an agent from before 0.4.0. */
export const levelIn = (caller: Caller, inboxId: Id): AgentLevel => caller.levels?.[inboxId] ?? "act";

export function mayOf(caller: Caller): May {
  const act = caller.inboxIds === undefined || caller.inboxIds.some((id) => levelIn(caller, id) === "act");
  return { act, draft: act || caller.inboxIds!.some((id) => levelIn(caller, id) === "draft") };
}
