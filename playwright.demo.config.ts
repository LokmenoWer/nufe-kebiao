import { defineConfig } from "@playwright/test";
import config from "./playwright.config";

// The demo server sets PUBLIC_BASE_URL to localhost so that cookies and CSRF checks work exactly as in production.
const baseURL = "http://localhost:8765";
const python = process.platform === "win32" ? ".venv\\Scripts\\python.exe" : ".venv/bin/python";

export default defineConfig({
  testDir: "./tests/demo",
  workers: 1,
  use: { ...config.use, baseURL },
  webServer: {
    command: `${python} scripts/demo_server.py`,
    env: { HOT_RELOAD_WATCH: "false", PYTHON_DOTENV_DISABLED: "1" },
    url: baseURL,
    reuseExistingServer: false,
    gracefulShutdown: { signal: "SIGTERM", timeout: 5_000 },
  },
});
