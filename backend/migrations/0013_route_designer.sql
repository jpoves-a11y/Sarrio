ALTER TABLE `planned_routes` ADD `origin` text DEFAULT 'file' NOT NULL;--> statement-breakpoint
ALTER TABLE `planned_routes` ADD `waypoints` text;--> statement-breakpoint
ALTER TABLE `planned_routes` ADD `stats` text;--> statement-breakpoint
ALTER TABLE `planned_routes` ADD `updated_at` integer;