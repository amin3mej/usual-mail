-- Finds what the agents' log says of one thread (docs/contract-agents.md, "What it read and did"; 0.4.0), so the names of
-- its files and drafts go when its mail does. An index only: an older version opens the store as before.
CREATE INDEX `agent_log_thread` ON `agent_log` (`thread_id`) WHERE thread_id IS NOT NULL;
