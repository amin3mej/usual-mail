-- Outlook mailboxes (docs/contract-sync.md; 0.4.0): the app registration a mailbox was last connected with by signing in with
-- Microsoft, as JSON, no secret; and on a message, for a mailbox whose messages move one by one, whether it goes back into
-- the inbox with its thread and the folder it was taken from. New columns only: an older version opens the store as before.
ALTER TABLE `messages` ADD `returns` integer DEFAULT false NOT NULL;--> statement-breakpoint
ALTER TABLE `messages` ADD `folder` text;--> statement-breakpoint
ALTER TABLE `server_state` ADD `microsoft_client` text;