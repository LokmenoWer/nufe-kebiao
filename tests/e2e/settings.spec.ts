import { expect, test, type Page } from "@playwright/test";
import { openWorkspace, student } from "./fixtures";

function deferredResponse() {
  let release!: () => void;
  const wait = new Promise<void>((resolve) => {
    release = resolve;
  });
  return { wait, release };
}

async function openSettings(page: Page) {
  await openWorkspace(page);
  await page.getByRole("button", { name: "设置", exact: true }).click();
  await expect(page.getByRole("heading", { name: "设置与账号" })).toBeVisible();
}

test("sync history distinguishes loading, retry, empty, and cached records", async ({ page }) => {
  const { wait, release } = deferredResponse();
  let result = "error";
  await page.route("**/api/refresh-log", async (route) => {
    await wait;
    if (result === "error") return route.fulfill({ status: 503, json: { detail: "同步服务不可用" } });
    const log = { trigger: "scheduled", ok: 1, message: "8 条排课", at: 1794272820 };
    return route.fulfill({ json: result === "empty" ? [] : [log] });
  });
  await openSettings(page);
  const refresh = page.getByRole("button", { name: "刷新记录" });
  await expect(refresh).toBeDisabled();
  await expect(page.getByText("正在读取同步记录…")).toBeVisible();
  await expect(page.getByText("暂无同步记录")).toBeHidden();
  release();
  await expect(page.getByRole("alert")).toContainText("同步服务不可用");
  result = "empty";
  await page.getByRole("button", { name: "重试" }).click();
  await expect(page.getByText("暂无同步记录")).toBeVisible();
  result = "success";
  await refresh.click();
  await expect(page.getByText("定时同步成功")).toBeVisible();
  result = "error";
  await refresh.click();
  await expect(page.getByRole("alert")).toContainText("以下为上次读取的记录");
  await expect(page.getByText("定时同步成功")).toBeVisible();
});

test("appearance changes survive navigation on a narrow screen", async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 780 });
  await page.route("**/api/refresh-log", (route) => route.fulfill({ json: [] }));
  await openSettings(page);
  const style = page.getByRole("group", { name: "界面风格" });
  const mode = page.getByRole("group", { name: "颜色模式" });
  await style.getByRole("button", { name: "手帐" }).click();
  await mode.getByRole("button", { name: "深色" }).click();
  await page.reload();
  await page.getByRole("button", { name: "设置", exact: true }).click();
  await expect(style.getByRole("button", { name: "手帐" })).toHaveAttribute("aria-pressed", "true");
  await expect(mode.getByRole("button", { name: "深色" })).toHaveAttribute("aria-pressed", "true");
  await expect(page.locator("html")).toHaveAttribute("data-theme", "dark");
  const layout = page.locator(".settings-layout");
  await expect(layout).toHaveCSS("display", "grid");
  await expect.poll(() => layout.evaluate((element) => element.scrollWidth - element.clientWidth)).toBe(0);
});

test("account deletion needs confirmation and reports only server-confirmed success", async ({ page }) => {
  let attempts = 0;
  await page.route("**/api/refresh-log", (route) => route.fulfill({ json: [] }));
  await page.route("**/api/account/delete", (route) => {
    attempts += 1;
    return route.fulfill({ json: { ok: attempts === 2 } });
  });
  await openSettings(page);
  const remove = page.getByRole("button", { name: "删除我的账号与所有数据" });
  const dialog = page.getByRole("alertdialog");
  await remove.click();
  await expect(dialog).toContainText(student.student_id);
  await page.keyboard.press("Escape");
  await expect(dialog).toBeHidden();
  expect(attempts).toBe(0);
  await remove.click();
  await dialog.getByRole("button", { name: "永久删除" }).click();
  await expect(page.getByText(/未能确认操作结果/)).toBeVisible();
  await expect(remove).toBeEnabled();
  await remove.click();
  await dialog.getByRole("button", { name: "永久删除" }).click();
  await expect(page.getByText("本站账号与数据已删除")).toBeVisible();
  await expect(page.locator(".login-page")).toBeVisible();
  expect(attempts).toBe(2);
});

test("forgetting saved credentials keeps the current login and cannot be submitted twice", async ({
  page,
}) => {
  const { wait, release } = deferredResponse();
  await page.route("**/api/refresh-log", (route) => route.fulfill({ json: [] }));
  await page.route("**/api/credentials/forget", async (route) => {
    await wait;
    await route.fulfill({ json: { ok: true } });
  });
  await openWorkspace(page);
  await page.route("**/api/me", (route) => route.fulfill({ json: { ...student, cred_mode: "password" } }));
  await page.reload();
  await page.getByRole("button", { name: "设置", exact: true }).click();
  const forget = page.getByRole("button", { name: /删除密码/ });
  await forget.click();
  await page.getByRole("alertdialog").getByRole("button", { name: "删除密码" }).click();
  await expect(forget).toBeDisabled();
  await expect(page.getByRole("button", { name: "退出当前设备" })).toBeDisabled();
  release();
  await expect(page.getByText("未保存密码")).toBeVisible();
  await expect(page.getByRole("button", { name: "退出当前设备" })).toBeEnabled();
});
