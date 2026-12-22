import { expect, test } from "@playwright/test";
import { openWorkspace, student, timetable } from "./fixtures";

test.beforeEach(async ({ page }) => {
  // Tuesday of week 10. Freeze Date while allowing UI timers to run.
  await page.clock.setFixedTime(new Date("2026-11-10T01:20:00Z"));
});

test("首次加载定位本周，切换视图后记住日期，课程详情可用键盘关闭", async ({ page }) => {
  await openWorkspace(page);
  await expect(page).toHaveURL(/#sem=161&w=10&view=week$/);
  await expect(page).toHaveTitle("第 10 周 · 南财课表");
  await expect(page.locator(".focus-card")).toContainText("微观经济学");
  const lesson = page.locator(".lesson-block").filter({ hasText: "微观经济学" });
  await lesson.click();
  const dialog = page.getByRole("dialog", { name: "微观经济学" });
  await expect(dialog).toContainText("博文楼 205");
  await page.keyboard.press("ArrowLeft");
  await expect(page).toHaveTitle("第 10 周 · 南财课表");
  await page.keyboard.press("Escape");
  await expect(lesson).toBeFocused();
  await page.getByRole("button", { name: "查看周日课程" }).click();
  await expect(page).toHaveURL(/w=10&view=day&d=6/);
  await page.keyboard.press("ArrowRight");
  await expect(page).toHaveURL(/w=11&view=day&d=0/);
  await page.reload();
  await expect(page.getByRole("heading", { name: /周一 · 11 月 16 日/ })).toBeVisible();
  await page.keyboard.press("t");
  await expect(page).toHaveURL(/w=10&view=day&d=1/);
});

test("跨学期回到今天重新计算周次，旧刷新响应不能覆盖缺少课表的学期", async ({ page }) => {
  let release!: () => void;
  const delayed = new Promise<void>((resolve) => {
    release = resolve;
  });
  await openWorkspace(page);
  await expect(page).toHaveTitle("第 10 周 · 南财课表");
  await page.route("**/api/timetable?semester_id=160", (route) =>
    route.fulfill({ status: 404, json: { detail: "尚未抓取" } }),
  );
  await page.route("**/api/refresh", async (route) => {
    expect(route.request().headers()["x-csrf-token"]).toBe(student.csrf);
    await delayed;
    return route.fulfill({ json: { ok: true, timetable } });
  });
  const sent = page.waitForRequest("**/api/refresh");
  await page.getByRole("button", { name: "同步课表" }).click();
  await sent;
  await page.getByLabel("选择学期").selectOption("160");
  await expect(page.getByText("这个学期还没有课表")).toBeVisible();
  release();
  await expect(page.getByText("课表已更新")).toBeVisible();
  await expect(page.getByText("这个学期还没有课表")).toBeVisible();
  await page.getByRole("button", { name: "回到今天" }).click();
  await expect(page).toHaveURL(/sem=161&w=10&view=week/);
  await expect(page.getByRole("button", { name: "查看周二课程" })).toHaveAttribute("aria-current", "date");
});

test("窄屏周视图同屏容纳七天，侧栏打开时不响应课表快捷键", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 700 });
  await openWorkspace(page);
  await expect(page.locator(".compact-week-grid .week-day")).toHaveCount(7);
  const workspace = page.locator(".workspace-scroll");
  expect(await workspace.evaluate((el) => el.scrollWidth - el.clientWidth)).toBe(0);
  await page.getByRole("button", { name: "打开导航" }).click();
  await page.keyboard.press("ArrowLeft");
  await page.keyboard.press("Escape");
  await expect(page.getByRole("button", { name: "打开导航" })).toBeFocused();
  await expect(page).toHaveURL(/w=10&view=week/);
  await page.getByRole("button", { name: /周二 2 节/ }).click();
  await expect(page.locator(".day-lesson")).toHaveCount(2);
});

test("读课表出错后可以重试，已有链接保留指定周次", async ({ page }) => {
  await page.route("**/api/me", (route) => route.fulfill({ json: student }));
  let failed = true;
  await page.route("**/api/timetable?*", (route) =>
    failed
      ? route.fulfill({ status: 503, json: { detail: "暂时不可用" } })
      : route.fulfill({ json: timetable }),
  );
  await page.goto("/#sem=161&w=5&view=day&d=2");
  await expect(page.getByText("课表暂时加载失败")).toBeVisible();
  failed = false;
  await page.getByRole("button", { name: "重新加载" }).click();
  await expect(page).toHaveTitle("第 5 周 · 南财课表");
  await expect(page.getByRole("heading", { name: /周三 · 10 月 7 日/ })).toBeVisible();
});

test("后台同步完成后更新课程，保留用户选择的日期和视图", async ({ page }) => {
  await page.clock.install({ time: new Date("2026-11-10T01:20:00Z") });
  let pending = true;
  const latest = (timetable.fetched_at ?? 0) + 90;
  await page.route("**/api/me", (route) =>
    route.fulfill({
      json: {
        ...student,
        refresh_pending: pending,
        last_success_at: pending ? student.last_success_at : latest,
      },
    }),
  );
  await page.route("**/api/timetable?*", (route) =>
    route.fulfill({
      json: pending
        ? timetable
        : {
            ...timetable,
            fetched_at: latest,
            activities: timetable.activities.map((activity) => ({ ...activity, room: "新教室 105" })),
          },
    }),
  );
  await page.goto("/");
  await page.getByRole("button", { name: "查看周二课程" }).click();
  await expect(page.locator(".day-view")).toContainText("博文楼 205");
  pending = false;
  await page.clock.fastForward(16000);
  await expect(page.locator(".day-view")).toContainText("新教室 105");
  await expect(page).toHaveURL(/sem=161&w=10&view=day&d=1/);
});
