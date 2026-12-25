-- Which draft each mail sent was (docs/contract-sending.md, "Once it is sent"; 0.4.0), so an app that never heard how its
-- send went is told that it went. A new column and an index only: an older version opens the store as before.
ALTER TABLE `sent_message_ids` ADD `draft_id` text;--> statement-breakpoint
CREATE INDEX `sent_message_ids_draft` ON `sent_message_ids` (`draft_id`) WHERE draft_id IS NOT NULL;