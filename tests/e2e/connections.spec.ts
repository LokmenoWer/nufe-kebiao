import { expect, test, type Page } from "@playwright/test";
import { openWorkspace } from "./fixtures";

async function openConnections(page: Page) {
  await openWorkspace(page);
  await page
    .getByRole("navigation")
    .getByRole("button", { name: /^同步(与订阅)?$/ })
    .click();
  await expect(page.getByRole("tab", { name: /日历订阅/ })).toHaveAttribute("aria-selected", "true");
}

test("calendar reminders preserve query parameters and keyboard navigation preserves account settings", async ({
  page,
}) => {
  const email = "timetable@example.org";
  await page.route("**/api/ics/rotate", (route) =>
    route.fulfill({ json: { ics_url: "https://example.org/events.ics?type=all" } }),
  );
  await page.route("**/api/email/start", (route) =>
    route.fulfill({ json: { pending_email: email, retry_after: 60, expires_in: 600 } }),
  );
  await page.route("**/api/email/verify", (route) =>
    route.fulfill({ json: { available: true, email, notify_status: true, notify_changes: true } }),
  );
  await page.route("**/api/email/prefs", (route) =>
    route.fulfill({ status: 502, json: { detail: "暂时无法更新提醒" } }),
  );
  await openConnections(page);
  await page.getByRole("button", { name: "生成订阅链接" }).click();
  const calendar = page.getByLabel("日历订阅链接", { exact: true });
  await expect(calendar).toHaveValue("https://example.org/events.ics?type=all");
  await page.getByLabel("上课提醒").selectOption("15");
  await expect(calendar).toHaveValue("https://example.org/events.ics?type=all&alarm=15");
  await page.getByRole("tab", { name: /日历订阅/ }).press("ArrowDown");
  await expect(page.getByRole("tab", { name: /邮件通知/ })).toBeFocused();
  const field = page.getByLabel("通知邮箱");
  await field.fill(email);
  await field.press("Enter");
  const code = page.getByLabel("6 位验证码");
  await code.fill("123456");
  await code.press("Enter");
  await expect(page.getByText(email, { exact: true })).toBeVisible();
  const toggle = page.getByRole("checkbox", { name: /同步状态提醒/ });
  await toggle.press("Space");
  await expect(page.getByRole("alert")).toHaveText("暂时无法更新提醒");
  await expect(toggle).toBeChecked();
  await page.getByRole("tab", { name: /邮件通知/ }).press("Home");
  await expect(calendar).toHaveValue("https://example.org/events.ics?type=all&alarm=15");
});

test("rotation clears scripts, reloads linked devices and drops invalid pairing links", async ({ page }) => {
  await page.addInitScript(() => Object.defineProperty(navigator, "clipboard", { value: undefined }));
  let token = 0;
  await page.route("**/api/widget/rotate", (route) => {
    token++;
    return route.fulfill({
      json: {
        widget_url: `https://example.org/widget/${token}`,
        mobile_url: `https://example.org/mobile/${token}`,
      },
    });
  });
  await page.route("**/api/widget/script", (route) =>
    route.fulfill({ body: "// example widget", contentType: "text/javascript" }),
  );
  await page.route("**/api/mobile/devices", (route) =>
    route.fulfill({
      json: {
        devices: token < 3 ? [{ id: "A", name: "测试手机", created_at: 1778123456, last_seen_at: null }] : [],
      },
    }),
  );
  await page.route("**/api/mobile/pair", (route) =>
    token < 3
      ? route.fulfill({ json: { pair_url: "nufekebiao://setup?pair=test", expires_in: 300 } })
      : route.fulfill({ status: 409, json: { detail: "暂时无法配对" } }),
  );
  await openConnections(page);
  await page.getByRole("tab", { name: /iOS/ }).click();
  await page.getByRole("button", { name: "生成小组件链接" }).click();
  await page.getByRole("button", { name: "复制脚本" }).click();
  const script = page.getByLabel("小组件脚本，手动全选复制");
  await expect(script).toHaveValue("// example widget");
  const rotate = async () => {
    await page.getByRole("button", { name: "重新生成", exact: true }).click();
    await page.getByRole("alertdialog").getByRole("button", { name: "重新生成" }).click();
  };
  await rotate();
  await expect(script).toBeHidden();
  await page.getByRole("tab", { name: /安卓/ }).click();
  await expect(page.getByText("测试手机")).toBeVisible();
  await page.getByRole("button", { name: "绑定新设备" }).click();
  const pair = page.getByLabel("安卓配对链接", { exact: true });
  await expect(pair).toBeVisible();
  await rotate();
  await expect(page.getByRole("alert")).toHaveText("暂时无法配对");
  await expect(pair).toBeHidden();
  await expect(page.getByText("测试手机")).toBeHidden();
  await expect(page.getByText("暂无已绑定设备")).toBeVisible();
});

test("VPN reports SMS errors and subscription rotation replaces the displayed URL", async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 800 });
  await page.route("**/api/webvpn", (route) => route.fulfill({ json: { enabled: false, logged_in: false } }));
  await page.route("**/api/webvpn/login", (route) =>
    route.fulfill({ json: { need: "sms", flow_id: "mock", error: "短信发送未成功", retry_after: 0 } }),
  );
  await page.route("**/api/webvpn/sms/send", (route) =>
    route.fulfill({ json: { retry_after: 60, message: "验证码已发送" } }),
  );
  await page.route("**/api/webvpn/sms/verify", (route) =>
    route.fulfill({ json: { enabled: true, logged_in: true, mode: "server" } }),
  );
  const device = {
    id: "D",
    platform: "macos-arm64",
    status: "pending",
    active: false,
    online: false,
    port: 10988,
    subscription_url: "https://example.org/old",
    target: "mihomo",
    enabled: true,
  };
  await page.route("**/api/proxy-subscription", (route) =>
    route.fulfill({ json: { devices: [device], platforms: ["macos-arm64"], targets: ["mihomo"] } }),
  );
  await page.route("**/api/proxy-subscription/rotate", (route) =>
    route.fulfill({ json: { subscription_url: "https://example.org/new" } }),
  );
  await openConnections(page);
  await page.getByRole("tab", { name: /日历订阅/ }).press("End");
  await page.getByLabel("统一身份认证密码").fill("demo");
  await page.getByRole("button", { name: "登录并启用" }).click();
  await expect(page.getByRole("alert")).toHaveText("短信发送未成功");
  await page.getByRole("button", { name: "重新发送" }).click();
  await expect(page.getByRole("button", { name: /秒后可重发/ })).toBeDisabled();
  await page.getByLabel("短信验证码").fill("123456");
  await page.getByRole("button", { name: "验证并启用" }).click();
  const link = page.getByLabel("本机智能订阅链接", { exact: true });
  await expect(link).toHaveValue("https://example.org/old");
  await page.getByRole("button", { name: "轮换链接" }).click();
  await page.getByRole("alertdialog").getByRole("button", { name: "重新生成" }).click();
  await expect(link).toHaveValue("https://example.org/new");
  const workspace = page.locator(".workspace-scroll");
  expect(await workspace.evaluate((el) => el.scrollWidth - el.clientWidth)).toBe(0);
});

test("device lookup errors can be retried; disabling the shared credential also clears iOS state", async ({
  page,
}) => {
  await page.route("**/api/widget/rotate", (route) =>
    route.fulfill({
      json: { widget_url: "https://example.org/widget/s", mobile_url: "https://example.org/mobile/s" },
    }),
  );
  await page.route("**/api/mobile/pair", (route) =>
    route.fulfill({ json: { pair_url: "nufekebiao://setup?pair=example", expires_in: 300 } }),
  );
  await page.route("**/api/widget/disable", (route) => route.fulfill({ json: { ok: true } }));
  let available = false;
  await page.route("**/api/mobile/devices", (route) =>
    available
      ? route.fulfill({ json: { devices: [] } })
      : route.fulfill({ status: 503, json: { detail: "设备列表暂时不可用" } }),
  );
  await openConnections(page);
  await page.getByRole("tab", { name: /安卓/ }).click();
  await page.getByText("旧版 App 配对与设备管理", { exact: true }).click();
  await page.getByRole("button", { name: "生成配对链接" }).click();
  await expect(page.getByRole("alert")).toHaveText("设备列表暂时不可用");
  available = true;
  await page.getByRole("button", { name: "重新加载" }).click();
  await expect(page.getByText("暂无已绑定设备")).toBeVisible();
  await page.getByRole("button", { name: "停用", exact: true }).click();
  await page.getByRole("alertdialog").getByRole("button", { name: "停用" }).click();
  await expect(page.getByText("链接已停用。")).toBeVisible();
  await page.getByRole("tab", { name: /iOS/ }).click();
  await expect(page.getByRole("button", { name: "生成小组件链接" })).toBeVisible();
});
