-- Writing and sending (docs/contract-sending.md; 0.4.0): what a draft is sent from, quotes and passes on, when a held one
-- goes out and who sent it, the files added to it (their bytes a part a row, so no row is larger than a Durable Object's
-- store takes), and per inbox the name people see, the signature, the added addresses and the ones the mailbox knows.
-- New tables and columns only, no table rebuild: an older version opens the store as before and leaves a held draft be.
CREATE TABLE `draft_file_parts` (
	`file_id` text NOT NULL,
	`n` integer NOT NULL,
	`data` blob NOT NULL,
	PRIMARY KEY(`file_id`, `n`),
	FOREIGN KEY (`file_id`) REFERENCES `draft_files`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE TABLE `draft_files` (
	`id` text PRIMARY KEY NOT NULL,
	`draft_id` text NOT NULL,
	`filename` text NOT NULL,
	`mime_type` text NOT NULL,
	`size` integer NOT NULL,
	`created_at` integer NOT NULL,
	FOREIGN KEY (`draft_id`) REFERENCES `drafts`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE INDEX `draft_files_draft` ON `draft_files` (`draft_id`);--> statement-breakpoint
ALTER TABLE `drafts` ADD `from_email` text;--> statement-breakpoint
ALTER TABLE `drafts` ADD `quote` integer DEFAULT false NOT NULL;--> statement-breakpoint
ALTER TABLE `drafts` ADD `forward_of` text;--> statement-breakpoint
ALTER TABLE `drafts` ADD `dropped_files` text DEFAULT '[]' NOT NULL;--> statement-breakpoint
ALTER TABLE `drafts` ADD `send_at` integer;--> statement-breakpoint
ALTER TABLE `drafts` ADD `sent_by` text;--> statement-breakpoint
ALTER TABLE `drafts` ADD `sent_tz` text;--> statement-breakpoint
CREATE INDEX `drafts_send_at` ON `drafts` (`send_at`) WHERE send_at IS NOT NULL;--> statement-breakpoint
ALTER TABLE `inboxes` ADD `sender_name` text;--> statement-breakpoint
ALTER TABLE `inboxes` ADD `signature` text DEFAULT '' NOT NULL;--> statement-breakpoint
ALTER TABLE `inboxes` ADD `send_aliases` text DEFAULT '[]' NOT NULL;--> statement-breakpoint
ALTER TABLE `inboxes` ADD `mailbox_addresses` text;
