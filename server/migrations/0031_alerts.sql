-- Alerts for mail that matters (docs/contract-alerts.md; 0.4.0): which mail waits to be decided or raised one, the senders
-- a person chose for, each inbox's choice, and how a phone is reached (sealed). New tables and columns only, no table
-- rebuild: an older version opens the store as before and raises none.
CREATE TABLE `alert_senders` (
	`inbox_id` text NOT NULL,
	`address` text NOT NULL,
	`alerts` text NOT NULL,
	PRIMARY KEY(`inbox_id`, `address`),
	FOREIGN KEY (`inbox_id`) REFERENCES `inboxes`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE TABLE `alerts` (
	`id` text PRIMARY KEY NOT NULL,
	`inbox_id` text NOT NULL,
	`thread_id` text,
	`message_id` text,
	`draft_id` text,
	`kind` text,
	`at` integer NOT NULL,
	`due_by` integer,
	FOREIGN KEY (`inbox_id`) REFERENCES `inboxes`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE INDEX `alerts_at` ON `alerts` (`at`);--> statement-breakpoint
CREATE INDEX `alerts_due` ON `alerts` (`due_by`) WHERE due_by IS NOT NULL;--> statement-breakpoint
CREATE INDEX `alerts_thread` ON `alerts` (`thread_id`);--> statement-breakpoint
ALTER TABLE `devices` ADD `push` text;--> statement-breakpoint
ALTER TABLE `inboxes` ADD `alerts` text;