-- Answers owed (docs/contract-answers.md; 0.4.0): what is known of a thread's newest message as mail that wants an answer,
-- the message "No reply needed" was said of, who owes an answer as served, when to look again, and whether the AI is asked.
-- New columns only: an older version opens the store as before. Mail of the last 30 days is looked at once, at the first start.
ALTER TABLE `threads` ADD `answer` text;--> statement-breakpoint
ALTER TABLE `threads` ADD `no_answer_for` text;--> statement-breakpoint
ALTER TABLE `threads` ADD `answer_owed_by` text;--> statement-breakpoint
ALTER TABLE `threads` ADD `answer_look_at` integer;--> statement-breakpoint
ALTER TABLE `threads` ADD `answer_ask` integer DEFAULT false NOT NULL;--> statement-breakpoint
CREATE INDEX `threads_answers` ON `threads` (`answer_look_at`) WHERE answer_look_at IS NOT NULL;--> statement-breakpoint
UPDATE `threads` SET `answer_look_at` = 0 WHERE `removed` = 0 AND `trashed` = 0 AND `last_message_at` > (CAST(strftime('%s', 'now') AS INTEGER) - 2592000) * 1000;
