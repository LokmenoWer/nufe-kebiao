import { expect, test } from "@playwright/test";

// Exercise the actual versioned production assets, CSP, FastAPI routes and an isolated SQLite database.
test("演示服务器可加载生产页面、完成验证、查看课表和教务信息并退出", async ({ page }) => {
  const errors: string[] = [];
  page.on("pageerror", (error) => errors.push(error.message));
  page.on("response", (response) => {
    if (
      response.status() >= 400 &&
      !(response.status() === 401 && new URL(response.url()).pathname === "/api/me")
    ) {
      errors.push(`${response.status()} ${new URL(response.url()).pathname}`);
    }
  });
  await page.goto("/");
  await expect(page.getByRole("heading", { name: "南财课表" })).toBeVisible();
  await page.evaluate(() => document.fonts.ready);
  expect(await page.evaluate(() => document.fonts.check('42px "Ma Shan Zheng"'))).toBe(true);
  await page.getByLabel("学号", { exact: true }).fill("20990099");
  await page.getByLabel("密码", { exact: true }).fill("captcha");
  await page.locator("#agreement").check();
  await page.getByRole("button", { name: "登录并同步课表" }).click();
  const replacement = page.waitForResponse("**/api/login/captcha-image");
  await page.getByRole("button", { name: "换一张" }).click();
  expect((await replacement).ok()).toBe(true);
  await page.getByPlaceholder("输入图中的字符").fill("abcd");
  await page.getByRole("button", { name: "继续" }).click();

  // Use a known week so the test remains valid during holidays and after the sample semester.
  await expect(page.locator(".week-navigator")).toBeVisible();
  await page.evaluate(() => {
    const hash = new URLSearchParams(location.hash.slice(1));
    hash.set("w", "6");
    location.hash = hash.toString();
  });
  await page.reload();
  await page.locator(".lesson-block").first().click();
  await expect(page.getByRole("dialog")).toContainText("课程详情");
  await page.getByRole("button", { name: "同班同学" }).click();
  await expect(page.getByRole("cell", { name: "00991002" })).toBeVisible();
  await expect(page.getByRole("cell", { name: "序号 2" })).toBeVisible();
  const lesson = page.getByRole("dialog");
  await lesson.getByRole("searchbox", { name: /行政班/ }).fill("示例二班");
  await expect(lesson.getByRole("cell")).toHaveText(["陈晨", "示例二班", "序号 2"]);
  await lesson.getByRole("button", { name: "关闭" }).click();
  await expect(page.getByRole("dialog")).toHaveCount(0);

  await page.getByRole("button", { name: "学期总览" }).click();
  const term = page.getByRole("dialog", { name: "学期总览" });
  await term.getByRole("button", { name: /社会实践/ }).click();
  await expect(term).toContainText("排课尚未发布");
  await term.getByRole("button", { name: "同班同学" }).click();
  await expect(term.getByRole("cell", { name: "序号 2" })).toBeVisible();
  await term.getByRole("button", { name: "待办" }).click();
  await expect(term).toContainText("总结性评教");
  await expect(term).toContainText("2 项");
  await term.getByRole("button", { name: "校历" }).click();
  await expect(term).toContainText("教学实践周");
  await term.getByRole("button", { name: /第 19 周/ }).click();
  await expect(page.locator(".week-navigator h2")).toContainText("第 19 周");

  const nav = page.getByRole("navigation", { name: "主导航" });
  await nav.getByRole("button", { name: "学习助手" }).click();
  await expect(page.locator(".next-exam-card")).toContainText("线性代数");
  await page.getByRole("button", { name: "成绩中心" }).click();
  await page.getByRole("button", { name: "查看高等数学成绩明细" }).click();
  await expect(page.getByRole("dialog")).toContainText("平时成绩");
  await page.keyboard.press("Escape");
  const sections = page.getByRole("navigation", { name: "学习助手功能" });
  for (const section of [
    "教务通知",
    "找自习教室",
    "全校开课",
    "毕业进度",
    "等级考试",
    "我的教材",
    "全校班级课表",
    "学籍卡片",
  ]) {
    await sections.getByRole("button", { name: section }).click();
    const panel = page.locator(".academic-panel");
    await expect(panel.getByRole("button", { name: "刷新", exact: true }).first()).toBeEnabled();
    await expect(panel.getByRole("alert")).toHaveCount(0);
    if (section === "找自习教室") {
      await panel.getByRole("button", { name: "教室课表" }).click();
      const rooms = page.getByRole("dialog", { name: "教室课表" });
      await rooms.getByRole("searchbox", { name: "教室名称" }).fill("Z3");
      await rooms.getByRole("button", { name: "搜索教室" }).click();
      await rooms.getByRole("button", { name: /Z3-101/ }).click();
      await rooms.getByLabel("选择周次").selectOption("6");
      const math = rooms.getByRole("article").filter({ hasText: "高等数学" });
      await expect(math).toContainText("Z3-101");
      await expect(math).toContainText("教师甲");
      await rooms.getByRole("button", { name: "关闭" }).click();
    }
  }
  await expect(page.locator(".academic-panel")).toContainText("20990099");
  for (const [name, selector] of [
    ["自动抢课", ".selection-page"],
    ["同步与订阅", ".connection-panel"],
    ["设置", ".settings-section"],
  ]) {
    await nav.getByRole("button", { name }).click();
    await expect(page.locator(selector).first()).toBeVisible();
  }
  await page.getByText("退出当前设备").click();
  await expect(page.locator("#password")).toBeVisible();
  expect(errors).toEqual([]);
});

test("离线扫码登录完成后进入课表", async ({ page }) => {
  await page.goto("/");
  await page.getByRole("tab", { name: "扫码登录" }).click();
  await page.locator("#agreement").check();
  await page.getByRole("button", { name: "显示登录二维码" }).click();
  await expect(page.getByAltText("统一身份认证登录二维码")).toBeVisible();
  await expect(page.locator(".schedule-page")).toBeVisible({ timeout: 20000 });
});
