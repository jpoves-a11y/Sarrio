CREATE TABLE `web_logins` (
	`id` text PRIMARY KEY NOT NULL,
	`code` text NOT NULL,
	`poll_secret_hash` text NOT NULL,
	`device_label` text NOT NULL,
	`user_id` text,
	`expires_at` integer NOT NULL,
	`created_at` integer DEFAULT (unixepoch() * 1000) NOT NULL,
	FOREIGN KEY (`user_id`) REFERENCES `users`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE UNIQUE INDEX `web_logins_code_uq` ON `web_logins` (`code`);--> statement-breakpoint
CREATE UNIQUE INDEX `web_logins_poll_uq` ON `web_logins` (`poll_secret_hash`);