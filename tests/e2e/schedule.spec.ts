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
  await expect(dialog.getByRole("button", { name: "同班同学" })).toHaveCount(0);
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

test("按所选学期和教学班读取同学，搜索保留教务顺序、学号前导零和原始序号", async ({ page }) => {
  const activities = timetable.activities
    .filter((activity) => activity.courseName === "大学英语")
    .map((activity, i) => ({ ...activity, lessonId: 900 + i, stdCount: 3, lessonCode: `01E100.0${i + 1}` }));
  await page.route("**/api/me", (route) => route.fulfill({ json: student }));
  await page.route("**/api/timetable?semester_id=160", (route) =>
    route.fulfill({ json: { ...timetable, semester_id: 160, activities } }),
  );
  let requests = 0;
  await page.route("**/api/lessons/900/classmates?semester_id=160", (route) => {
    requests++;
    return route.fulfill({
      json: {
        classmates: [
          { name: "赵明", student_code: "0023001", position: 1 },
          { name: "陈思", student_code: null, position: 2 },
          { name: "赵明", student_code: null, position: 3 },
        ],
      },
    });
  });
  await page.route("**/api/lessons/901/classmates?semester_id=160", (route) =>
    route.fulfill({ json: { classmates: [] } }),
  );
  await page.goto("/#sem=160&w=1&view=week");
  const lessons = page.locator(".lesson-block");
  await lessons.first().click();
  const dialog = page.getByRole("dialog", { name: "大学英语" });
  const classmates = dialog.getByRole("button", { name: "同班同学" });
  await expect(classmates).toBeVisible();
  await expect(dialog.getByText("选课人数")).toBeVisible();
  await expect(dialog.getByText(/教学班 01E100\.01/)).toBeVisible();
  await expect(dialog.getByText("3 人", { exact: true })).toBeVisible();
  expect(requests).toBe(0);
  await classmates.click();
  await expect(dialog.getByText(/教学班 01E100\.01/)).toBeVisible();
  const cells = dialog.getByRole("cell");
  await expect(cells).toHaveText(["赵明", "0023001", "陈思", "序号 2", "赵明", "序号 3"]);
  await expect(dialog.getByRole("columnheader", { name: "行政班" })).toHaveCount(0);
  const search = dialog.getByRole("searchbox");
  await search.fill("赵明");
  await expect(cells).toHaveText(["赵明", "0023001", "赵明", "序号 3"]);
  await search.fill("0023");
  await expect(cells).toHaveText(["赵明", "0023001"]);
  expect(requests).toBe(1);
  await dialog.getByRole("button", { name: "课程详情" }).click();
  await expect(dialog).toContainText("博远楼 106");
  await page.keyboard.press("Escape");
  await lessons.last().click();
  await classmates.click();
  await expect(dialog).toContainText("当前未能读取名单");
  await expect(dialog).toContainText("「（新）本科生教务」中打开课表，点课程详情里的「同学」查看");
  await expect(dialog).not.toContainText("赵明");
});

test("统一认证失效保留课表，不再索要移动教务密码，重试当前课程即可恢复", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 620 });
  await page.route("**/api/me", (route) => route.fulfill({ json: student }));
  await page.route("**/api/timetable?*", (route) =>
    route.fulfill({ json: { ...timetable, activities: [{ ...timetable.activities[2], lessonId: 913 }] } }),
  );
  let loads = 0;
  await page.route("**/api/lessons/913/classmates?semester_id=161", (route) => {
    loads++;
    return loads > 1
      ? route.fulfill({ json: { classmates: [{ name: "顾星", student_code: null, position: 1 }] } })
      : route.fulfill({ status: 428, json: { detail: "学校统一认证已过期，请重新登录南财课表后再试" } });
  });
  await page.goto("/");
  await page.locator(".focus-card").click();
  const dialog = page.getByRole("dialog", { name: "微观经济学" });
  await dialog.getByRole("button", { name: "同班同学" }).click();
  await expect(dialog.getByRole("alert")).toContainText("统一认证已过期");
  await expect(dialog.getByRole("button", { name: "重新登录" })).toBeVisible();
  await expect(dialog.locator("input[type=password]")).toHaveCount(0);
  await expect(dialog).toContainText("今日校园");
  expect(loads).toBe(1);
  await dialog.getByRole("button", { name: "重试" }).click();
  await expect(dialog.getByRole("cell")).toHaveText(["顾星", "序号 1"]);
  expect(loads).toBe(2);
  const storage = await page.evaluate(() => JSON.stringify([localStorage, sessionStorage]));
  expect(storage).not.toContain("顾星");
});

test("名单核对超过普通 GET 时限仍可显示，长时间无响应会停止并允许重试", async ({ page }) => {
  await page.clock.install({ time: new Date("2026-11-10T01:20:00Z") });
  await page.route("**/api/me", (route) => route.fulfill({ json: student }));
  await page.route("**/api/timetable?*", (route) =>
    route.fulfill({ json: { ...timetable, activities: [{ ...timetable.activities[2], lessonId: 915 }] } }),
  );
  const roster = { classmates: [{ name: "示例甲", student_code: "0001", position: 1 }] };
  let calls = 0;
  let respond!: () => void;
  const waiting = new Promise<void>((resolve) => (respond = resolve));
  await page.route("**/api/lessons/915/classmates?semester_id=161", async (route) => {
    const call = ++calls;
    if (call === 1) await waiting;
    if (call === 2) return;
    await route.fulfill({ json: roster });
  });
  await page.goto("/");
  await page.locator(".focus-card").click();
  const dialog = page.getByRole("dialog", { name: "微观经济学" });
  const show = dialog.getByRole("button", { name: "同班同学" });
  await show.click();
  await expect.poll(() => calls).toBe(1);
  await page.clock.fastForward(30_000);
  await expect(dialog.getByRole("status", { name: /核对选课/ })).toBeVisible();
  respond();
  await expect(dialog.getByRole("cell")).toHaveText(["示例甲", "0001"]);
  await dialog.getByRole("button", { name: "课程详情" }).click();
  await show.click();
  await expect.poll(() => calls).toBe(2);
  await page.clock.fastForward(76_000);
  await expect(dialog.getByRole("alert")).toContainText("请求超时");
  await dialog.getByRole("button", { name: "重试" }).click();
  await expect(dialog.getByRole("cell")).toHaveText(["示例甲", "0001"]);
  expect(calls).toBe(3);
});

test("学期总览按需读取无课次课程及其同学，校历跳转课表，待办展示数量", async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 720 });
  let roster = 0;
  const shared = { credits: 1, teachers: ["示例教师"], student_count: 2, course_type: "必修" };
  await page.route("**/api/academic/courses?semester_id=161", (route) =>
    route.fulfill({
      json: {
        courses: [
          { ...shared, lesson_id: 300, name: "毕业实践", code: "A.01", unpublished: true, meetings: [] },
          {
            ...shared,
            lesson_id: 302,
            name: "宏观经济学",
            code: "A.02",
            unpublished: false,
            meetings: [
              {
                date: "2026-09-22",
                original_date: "2026-09-21",
                start: "08:20",
                end: "09:45",
                teacher: "示例教师",
                room: "博远楼 101",
              },
            ],
          },
        ],
      },
    }),
  );
  await page.route("**/api/lessons/300/classmates?semester_id=161", (route) => {
    roster++;
    return route.fulfill({ json: { classmates: [{ name: "示例乙", student_code: "0002", position: 1 }] } });
  });
  await page.route("**/api/academic/calendar?semester_id=161", (route) =>
    route.fulfill({
      json: {
        start: "2026-09-07",
        end: "2027-01-17",
        weeks: 19,
        sunday_first: false,
        events: [],
      },
    }),
  );
  await page.route("**/api/academic/todos", (route) =>
    route.fulfill({ json: { todos: [{ name: "总结性评教", count: 2 }] } }),
  );
  await openWorkspace(page);
  await page.getByRole("button", { name: "学期总览" }).click();
  const dialog = page.getByRole("dialog", { name: "学期总览" });
  await expect(dialog).toContainText("共 2 门课程 · 1 门排课未发布");
  await dialog.getByRole("button", { name: /毕业实践/ }).click();
  await expect(dialog).toContainText("排课尚未发布");
  expect(roster).toBe(0);
  await dialog.getByRole("button", { name: "同班同学" }).click();
  await expect(dialog.getByRole("cell")).toHaveText(["示例乙", "0002"]);
  await dialog.getByRole("button", { name: "全部课程" }).click();
  await dialog.getByRole("button", { name: /宏观经济学/ }).click();
  await expect(dialog).toContainText("原定 2026-09-21");
  await expect(dialog).toContainText("博远楼 101");
  await expect(dialog).not.toContainText("示例乙");
  expect(roster).toBe(1);
  await dialog.getByRole("button", { name: "待办" }).click();
  await expect(dialog).toContainText("总结性评教");
  await expect(dialog).toContainText("2 项");
  await dialog.getByRole("button", { name: "校历" }).click();
  await expect(dialog).toContainText("19 周");
  await expect(dialog).toContainText("学校暂未发布本学期校历事项");
  await dialog.getByRole("button", { name: /第 19 周/ }).click();
  await expect(dialog).not.toBeVisible();
  await expect(page).toHaveURL(/w=19&view=week/);
  await page.reload();
  await expect(page.locator(".week-navigator h2")).toContainText("第 19 周");
  await expect(page.getByRole("button", { name: "下一周" })).toBeDisabled();
});

test("窄屏日视图中同学名单加载失败可重试，支持按行政班搜索", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 640 });
  await page.route("**/api/me", (route) => route.fulfill({ json: student }));
  await page.route("**/api/timetable?*", (route) =>
    route.fulfill({ json: { ...timetable, activities: [{ ...timetable.activities[2], lessonId: 912 }] } }),
  );
  const classmates = [
    { name: "周立", student_code: null, position: 1, adminclass: null },
    { name: "林小川", student_code: "0020260012", position: 2, adminclass: "国际经济与贸易2601" },
    { name: "王慧", student_code: null, position: 3, adminclass: "金融2602" },
  ];
  let ready = false;
  await page.route("**/api/lessons/912/classmates?semester_id=161", (route) =>
    ready
      ? route.fulfill({ json: { classmates } })
      : route.fulfill({ status: 502, json: { detail: "暂时无法读取同学名单" } }),
  );
  await page.goto("/#sem=161&w=10&view=day&d=1");
  await page.locator(".day-lesson").click();
  const dialog = page.getByRole("dialog");
  await dialog.getByRole("button", { name: "同班同学" }).click();
  await expect(dialog.getByRole("alert")).toContainText("暂时无法读取同学名单");
  ready = true;
  await dialog.getByRole("button", { name: "重试" }).click();
  await expect(dialog.getByRole("columnheader", { name: "行政班" })).toBeVisible();
  await expect(dialog.getByRole("row").filter({ hasText: "周立" }).getByRole("cell")).toHaveText([
    "周立",
    "—",
    "序号 1",
  ]);
  expect(await dialog.locator(".lesson-modal").evaluate((el) => el.scrollWidth - el.clientWidth)).toBe(0);
  expect(
    await dialog.getByRole("region", { name: "同学名单" }).evaluate((el) => el.scrollWidth - el.clientWidth),
  ).toBe(0);
  await dialog.getByRole("searchbox", { name: /行政班/ }).fill("金融");
  await expect(dialog.getByRole("cell")).toHaveText(["王慧", "金融2602", "序号 3"]);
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

test("长名单在窄屏内滚动，长姓名和班级不会遮挡学号，关闭后释放搜索条件", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 568 });
  await page.route("**/api/me", (route) => route.fulfill({ json: student }));
  const activity = { ...timetable.activities[2], lessonId: 914, stdCount: 59, lessonCode: "01E100.01" };
  await page.route("**/api/timetable?*", (route) =>
    route.fulfill({ json: { ...timetable, activities: [activity] } }),
  );
  const classmates = Array.from({ length: 59 }, (_, i) => ({
    name: i === 0 ? "AlexandriaExampleSurname" : `示例${i + 1}`,
    adminclass: i === 0 ? "国际经济与贸易（实验班）2601" : "示例二班",
    position: i + 1,
    student_code: i === 58 ? null : `00990${String(i + 1).padStart(4, "0")}`,
  }));
  let requests = 0;
  await page.route("**/api/lessons/914/classmates?semester_id=161", (route) => {
    requests++;
    return route.fulfill({ json: { classmates } });
  });
  await page.goto("/");
  const open = page.locator(".focus-card");
  await open.click();
  const dialog = page.getByRole("dialog", { name: "微观经济学" });
  const roster = dialog.getByRole("button", { name: "同班同学" });
  await roster.click();
  const list = dialog.getByRole("region", { name: "同学名单" });
  await expect(list.getByRole("row")).toHaveCount(60);
  await expect(dialog.getByRole("status")).toHaveText("共 59 人");
  expect(await list.evaluate((el) => el.scrollWidth - el.clientWidth)).toBe(0);
  const firstRow = list.getByRole("row").nth(1);
  for (const cell of await firstRow.getByRole("cell").all()) {
    expect(await cell.evaluate((el) => el.scrollWidth - el.clientWidth)).toBeLessThanOrEqual(1);
  }
  await list.getByRole("row").last().scrollIntoViewIfNeeded();
  await expect(list.getByText("序号 59")).toBeInViewport();
  await expect(list.getByRole("columnheader", { name: "姓名" })).toBeInViewport();
  const search = dialog.getByRole("searchbox");
  await search.fill("示例59");
  await expect(list.getByRole("cell")).toHaveText(["示例59", "示例二班", "序号 59"]);
  await dialog.getByRole("button", { name: "关闭" }).click();
  await expect(list).toHaveCount(0);
  await open.click();
  await roster.click();
  await expect(list.getByRole("row")).toHaveCount(60);
  await expect(search).toHaveValue("");
  expect(requests).toBe(2);
});
