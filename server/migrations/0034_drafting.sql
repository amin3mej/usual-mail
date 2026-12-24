-- Drafting an answer (docs/contract-drafting.md; 0.4.0): why the drafting model didn't answer last, kept apart from the AI's
-- state so it holds up no other job. A new column only: an older version opens the store as before.
ALTER TABLE `server_state` ADD `ai_draft_problem` text;