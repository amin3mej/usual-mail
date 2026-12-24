-- Agents and their limits (docs/contract-agents.md; 0.4.0): what an agent may do in each of its inboxes, what it read and
-- did, an assistant's sign-in and its tokens, and how much each mail shows of a way into an account, which no agent
-- sees (null in what is stored already: the start looks at the last days'). New tables, columns and an index only: an
-- older version opens the store as before, and knows no levels.
CREATE TABLE `agent_codes` (
	`code_hash` text PRIMARY KEY NOT NULL,
	`app` text NOT NULL,
	`redirect_uri` text NOT NULL,
	`challenge` text NOT NULL,
	`resource` text NOT NULL,
	`name` text NOT NULL,
	`levels` text NOT NULL,
	`replaces` text,
	`expires_at` integer NOT NULL,
	`agent_id` text
);
--> statement-breakpoint
CREATE TABLE `agent_log` (
	`id` text PRIMARY KEY NOT NULL,
	`agent_id` text NOT NULL,
	`at` integer NOT NULL,
	`kind` text NOT NULL,
	`inbox_id` text,
	`thread_id` text,
	`words` text,
	`count` integer NOT NULL,
	FOREIGN KEY (`inbox_id`) REFERENCES `inboxes`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE INDEX `agent_log_agent` ON `agent_log` (`agent_id`,`at`);--> statement-breakpoint
CREATE INDEX `agent_log_inbox` ON `agent_log` (`inbox_id`) WHERE inbox_id IS NOT NULL;--> statement-breakpoint
CREATE TABLE `agent_tokens` (
	`token_hash` text PRIMARY KEY NOT NULL,
	`agent_id` text NOT NULL,
	`kind` text NOT NULL,
	`parent` text,
	`created_at` integer NOT NULL,
	`expires_at` integer NOT NULL,
	`ended_at` integer
);
--> statement-breakpoint
CREATE INDEX `agent_tokens_agent` ON `agent_tokens` (`agent_id`);--> statement-breakpoint
ALTER TABLE `devices` ADD `levels` text;--> statement-breakpoint
ALTER TABLE `devices` ADD `app` text;--> statement-breakpoint
ALTER TABLE `messages` ADD `lets_in` integer;--> statement-breakpoint
CREATE INDEX `messages_lets_in` ON `messages` (`date`) WHERE lets_in IS NULL;--> statement-breakpoint
ALTER TABLE `pairing_codes` ADD `levels` text;--> statement-breakpoint
ALTER TABLE `threads` ADD `lets_in` integer DEFAULT 0 NOT NULL;