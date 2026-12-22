import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";
import { resolve } from "node:path";

export default defineConfig(({ command, mode }) => ({
  root: resolve(__dirname),
  base: command === "build" ? "/static/dist/" : "/",
  plugins: [react()],
  // The backend versions the entry URLs. Keep fonts, images and chunks relative to that version.
  experimental: {
    renderBuiltUrl(_filename, { hostType }) {
      if (hostType !== "html") return { relative: true };
    },
  },
  build: {
    outDir: resolve(__dirname, "../static/dist"),
    emptyOutDir: true,
    assetsInlineLimit: 0,
    sourcemap: false,
    target: "es2022",
  },
  server: {
    port: 5173,
    proxy:
      mode === "test"
        ? undefined
        : {
            "/api": "http://127.0.0.1:8765",
            "/widget": "http://127.0.0.1:8765",
            "/android": "http://127.0.0.1:8765",
          },
  },
}));
