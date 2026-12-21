import { defineConfig } from "vitest/config";
import react from "@vitejs/plugin-react";

// En desarrollo, la API es `wrangler dev` (http://localhost:8787). En producción, la web la sirve
// el propio Worker, así que todo va al mismo origen.
const api = process.env.SARRIO_API ?? "http://localhost:8787";

export default defineConfig({
  plugins: [react()],
  server: {
    proxy: { "/v1": api, "/avatars": api, "/health": api },
  },
  build: { outDir: "dist", sourcemap: false, chunkSizeWarningLimit: 2500 },
  worker: { format: "es" },
  test: { include: ["test/**/*.test.ts"], environment: "node" },
});
