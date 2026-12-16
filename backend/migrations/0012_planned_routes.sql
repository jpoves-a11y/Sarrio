CREATE TABLE `planned_route_tracks` (
	`route_id` text PRIMARY KEY NOT NULL,
	`encoding` text DEFAULT 'gz-json-v1' NOT NULL,
	`point_count` integer NOT NULL,
	`data` blob NOT NULL,
	FOREIGN KEY (`route_id`) REFERENCES `planned_routes`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE TABLE `planned_routes` (
	`id` text PRIMARY KEY NOT NULL,
	`user_id` text NOT NULL,
	`external_id` text NOT NULL,
	`title` text,
	`sport_type` text NOT NULL,
	`distance_m` real,
	`elev_gain_m` real,
	`elev_loss_m` real,
	`min_lat` real,
	`min_lon` real,
	`max_lat` real,
	`max_lon` real,
	`peak_ids` text DEFAULT '[]' NOT NULL,
	`created_at` integer DEFAULT (unixepoch() * 1000) NOT NULL,
	FOREIGN KEY (`user_id`) REFERENCES `users`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE UNIQUE INDEX `planned_routes_external_uq` ON `planned_routes` (`user_id`,`external_id`);--> statement-breakpoint
CREATE INDEX `planned_routes_user_idx` ON `planned_routes` (`user_id`,`created_at`);