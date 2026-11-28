// @ts-check
import node from "@astrojs/node";
import react from "@astrojs/react";
import tailwindcss from "@tailwindcss/vite";
import { defineConfig } from "astro/config";

// Where the Rust API listens. In production nginx sends /api straight to it;
// this proxy only serves `astro dev`.
const BACKEND = process.env.BACKEND_URL ?? "http://127.0.0.1:8787";

export default defineConfig({
  // Every page shows the signed-in user's data, so everything renders on demand.
  output: "server",
  adapter: node({ mode: "standalone" }),
  integrations: [react()],
  server: { host: "127.0.0.1", port: 4321 },
  // Hovering a link fetches its page, so the click that follows is instant.
  prefetch: { prefetchAll: true, defaultStrategy: "hover" },
  devToolbar: { enabled: false },
  vite: {
    plugins: [tailwindcss()],
    server: { proxy: { "/api": { target: BACKEND, changeOrigin: false } } },
  },
});
