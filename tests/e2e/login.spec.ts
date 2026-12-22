import { expect, test, type Page } from "@playwright/test";
import { student, timetable } from "./fixtures";

const smallImage = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==";
const secondImage = "data:image/gif;base64,R0lGODlhAQABAAAAACwAAAAAAQABAAA=";
async function signedOut(page: Page) {
  let loggedIn = false;
  await page.route("**/api/me", (route) =>
    route.fulfill(loggedIn ? { json: student } : { status: 401, json: { detail: "未登录" } }),
  );
  await page.route("**/api/timetable?*", (route) => route.fulfill({ json: timetable }));
  await page.goto("/");
  await expect(page.getByRole("heading", { name: "欢迎回来" })).toBeVisible();
  return () => {
    loggedIn = true;
    return { ok: true, csrf: student.csrf };
  };
}

async function enterCredentials(page: Page) {
  await page.getByLabel("学号", { exact: true }).fill(student.student_id);
  await page.getByLabel("密码", { exact: true }).fill("example");
}

test("先征得同意，刷新图形验证码后继续同一流程，短信验证通过后读取课表", async ({ page }) => {
  const finish = await signedOut(page);
  const requests: unknown[] = [];
  await page.route("**/api/login", (route) => {
    requests.push(route.request().postDataJSON());
    return route.fulfill({ json: { need: "captcha", flow_id: "flow", captcha_image: smallImage } });
  });
  await page.route("**/api/login/captcha-image", (route) =>
    route.fulfill({ json: { captcha_image: secondImage } }),
  );
  await page.route("**/api/login/captcha", (route) => {
    expect(route.request().postDataJSON()).toEqual({ flow_id: "flow", captcha: "abcd" });
    return route.fulfill({ json: { need: "mfa", method: "sms", phone: "138****", flow_id: "flow" } });
  });
  await page.route("**/api/login/sms/send", (route) =>
    route.fulfill({ json: { message: "已发送", retry_after: 60 } }),
  );
  await page.route("**/api/login/sms/verify", (route) => {
    expect(route.request().postDataJSON()).toEqual({ flow_id: "flow", code: "123456", trust_device: false });
    return route.fulfill({ json: finish() });
  });
  await enterCredentials(page);
  await page.getByRole("button", { name: "显示密码" }).click();
  await expect(page.locator("#password")).toHaveAttribute("type", "text");
  const submit = page.getByRole("button", { name: "登录并同步课表" });
  await submit.click();
  await expect(page.getByRole("alert")).toContainText("勾选");
  expect(requests).toHaveLength(0);
  await page.locator("#agreement").check();
  await submit.click();
  await page.getByRole("button", { name: "换一张" }).click();
  await expect(page.getByAltText("图形验证码")).toHaveAttribute("src", secondImage);
  expect(requests).toEqual([
    {
      student_id: student.student_id,
      password: "example",
      keep_login: true,
      remember_password: false,
      agree_terms: true,
    },
  ]);
  await page.getByPlaceholder("输入图中的字符").fill("abcd");
  await page.getByRole("button", { name: "继续" }).click();
  await page.getByRole("button", { name: "发送验证码" }).click();
  await expect(page.getByRole("button", { name: /秒后重发/ })).toBeDisabled();
  await page.getByLabel(/信任这台设备/).uncheck();
  await page.getByLabel("短信验证码").fill("123456");
  await page.getByRole("button", { name: "验证并登录" }).click();
  await expect(page.getByRole("heading", { name: /林知夏/ })).toBeVisible();
});

test("扫码切到后台后恢复轮询，短时网络中断后自动恢复", async ({ page }) => {
  const finish = await signedOut(page);
  const flow = { flow_id: "qr", need: "qr", qr_status: "waiting" };
  let polls = 0;
  await page.route("**/api/login/qr/start", (route) =>
    route.fulfill({ json: { ...flow, qr_image: smallImage } }),
  );
  await page.route("**/api/login/qr/poll", (route) => {
    polls++;
    if (polls === 1) return route.abort("failed");
    if (polls === 2) return route.fulfill({ json: { ...flow, qr_status: "scanned" } });
    return route.fulfill({ json: finish() });
  });
  await page.clock.install();
  await page.getByRole("tab", { name: "账号密码" }).press("ArrowRight");
  await page.locator("#agreement").check();
  await page.getByRole("button", { name: "显示登录二维码" }).click();
  await expect(page.getByAltText("统一身份认证登录二维码")).toBeVisible();
  const setHidden = (hidden: boolean) =>
    page.evaluate((value) => {
      Object.defineProperty(document, "hidden", { value, configurable: true });
      document.dispatchEvent(new Event("visibilitychange"));
    }, hidden);
  await setHidden(true);
  await page.clock.fastForward(3500);
  expect(polls).toBe(0);
  await setHidden(false);
  await expect(page.getByRole("alert")).toContainText("网络连接失败");
  await page.clock.fastForward(5100);
  await expect(page.getByText("已扫描，请在手机上确认")).toBeVisible();
  await page.clock.fastForward(2100);
  await expect(page.locator(".schedule-page")).toBeVisible();
});

test("滑块换图保留流程，返回时取消验证", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 640 });
  const slider = { background: smallImage, piece: smallImage, width: 280, height: 155 };
  await signedOut(page);
  await page.route("**/api/login", (route) =>
    route.fulfill({ json: { need: "slider", flow_id: "drag", slider } }),
  );
  await page.route("**/api/login/slider/refresh", (route) =>
    route.fulfill({ json: { slider: { ...slider, background: secondImage } } }),
  );
  await page.route("**/api/login/cancel", (route) => route.fulfill({ json: { ok: true } }));
  await enterCredentials(page);
  await page.locator("#agreement").check();
  await page.getByRole("button", { name: "登录并同步课表" }).click();
  await page.getByRole("button", { name: "换一张拼图" }).click();
  await expect(page.getByAltText("滑块验证码背景")).toHaveAttribute("src", secondImage);
  const cancelled = page.waitForRequest("**/api/login/cancel");
  await page.getByRole("button", { name: "返回登录" }).click();
  expect((await cancelled).postDataJSON()).toEqual({ flow_id: "drag" });
  await expect(page.getByLabel("学号", { exact: true })).toHaveValue(student.student_id);
  await expect(page.locator("#password")).toHaveValue("");
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBe(320);
});

test("无效的成功响应提供重试入口，主题偏好可恢复", async ({ page }) => {
  await page.route("**/api/me", (route) => route.fulfill({ status: 200, body: "<html>failed</html>" }));
  await page.goto("/");
  await expect(page.getByRole("alert")).toContainText("格式异常");
  await page.route("**/api/me", (route) => route.fulfill({ status: 401, json: {} }));
  await page.getByRole("button", { name: "重新加载" }).click();
  await page.getByRole("button", { name: "切换到深色" }).click();
  await page.getByRole("button", { name: "切换到手帐风格" }).click();
  await page.reload();
  await expect(page.locator("html")).toHaveAttribute("data-theme", "dark");
  await expect(page.locator("html")).toHaveAttribute("data-ui", "sketch");
});
