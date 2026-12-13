import { createApp, defaultDeps } from "./app";
import type { Env } from "./env";
import { polarCron } from "./services/polarWebhook";

const app = createApp();

export default {
  fetch: app.fetch,
  /** Cron (wrangler.toml): webhook de Polar y avisos de entrenos que la app no ha podido subir. */
  async scheduled(_controller: ScheduledController, env: Env) {
    const result = await polarCron(env, defaultDeps.getDb(env), fetch);
    if (result.webhook !== "fresh" || result.reminded) console.log("cron polar", JSON.stringify(result));
  },
} satisfies ExportedHandler<Env>;
