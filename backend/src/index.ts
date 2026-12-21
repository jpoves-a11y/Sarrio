import { createApp, defaultDeps } from "./app";
import type { Env } from "./env";
import { polarCron } from "./services/polarWebhook";
import { parseWebBundle, webResponse, type WebBundle } from "./lib/webBundle";
// La web compilada, empaquetada al desplegar (scripts/bundle-web.mjs, en el [build] de wrangler.toml)
import webBundleData from "../.web/bundle.bin";

const app = createApp();
let web: WebBundle | null = null;

export default {
  /** La API (`/v1`, `/health`, `/avatars`) y, para lo demás, la web de Sarrio. */
  fetch(request: Request, env: Env, ctx: ExecutionContext) {
    web ??= parseWebBundle(webBundleData);
    return webResponse(web, request) ?? app.fetch(request, env, ctx);
  },
  /** Cron (wrangler.toml): webhook de Polar y avisos de entrenos que la app no ha podido subir. */
  async scheduled(_controller: ScheduledController, env: Env) {
    const result = await polarCron(env, defaultDeps.getDb(env), fetch);
    if (result.webhook !== "fresh" || result.reminded) console.log("cron polar", JSON.stringify(result));
  },
} satisfies ExportedHandler<Env>;
