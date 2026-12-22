import { defineConfig } from "@playwright/test";

const baseURL = "http://127.0.0.1:5178";
export default defineConfig({
  testDir: "./tests/e2e",
  use: {
    baseURL,
    viewport: { width: 1440, height: 900 },
    timezoneId: "Asia/Shanghai",
    locale: "zh-CN",
    contextOptions: { reducedMotion: "reduce" },
    trace: "retain-on-failure",
  },
  webServer: {
    command: "npm run dev -- --mode test --host 127.0.0.1 --port 5178 --strictPort",
    url: baseURL,
    reuseExistingServer: false,
  },
});
