-- Acting on many mails at once (docs/contract.md, "Actions and undo"; 0.4.0): the records of one call on several threads
-- share a batch, so they are undone together. A new column only: an older version opens the store as before.
ALTER TABLE `actions` ADD `batch` text;--> statement-breakpoint
CREATE INDEX `actions_batch` ON `actions` (`batch`) WHERE batch IS NOT NULL;