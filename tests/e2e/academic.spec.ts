import { expect, test, type Page } from "@playwright/test";
import { openWorkspace } from "./fixtures";

async function openAcademic(page: Page) {
  await page.route("**/api/exams", (route) => route.fulfill({ json: { exams: [] } }));
  await openWorkspace(page);
  await page.getByRole("button", { name: /^学习/ }).click();
  await expect(page.getByText("暂无未结束的考试")).toBeVisible();
}

test("semester refresh keeps the query and a failed grade detail can be retried", async ({ page }) => {
  await page.route("**/api/grades?*", (route) => {
    const semester = new URL(route.request().url()).searchParams.get("semester_id");
    return route.fulfill({
      json: {
        grades: [
          {
            id: 1,
            course_name: semester === "160" ? "金融学" : "高等数学",
            published: true,
            passed: true,
            grade: 83,
            process_available: true,
            process_lesson_id: 10,
            process_grade_type_id: 23,
          },
        ],
        stats: { published: 1, passed_credits: 3, weighted_grade_point: 3.3, failed_count: 0 },
      },
    });
  });
  await page.route("**/api/grades/trend", (route) => route.fulfill({ json: { trend: [] } }));
  let ready = false;
  await page.route("**/api/grades/process?*", (route) =>
    ready
      ? route.fulfill({ json: { titles: ["平时成绩"], rows: [["85"]] } })
      : route.fulfill({ status: 502, json: { detail: "暂时无法获取成绩明细" } }),
  );
  await openAcademic(page);
  await page.getByRole("button", { name: "成绩中心" }).click();
  await expect(page.getByText("高等数学")).toBeVisible();
  await page.getByRole("combobox", { name: "选择学期" }).selectOption("160");
  await expect(page.getByText("金融学")).toBeVisible();
  const refresh = page.waitForRequest("**/api/grades?semester_id=160&refresh=1");
  await page.getByRole("button", { name: "刷新", exact: true }).click();
  await refresh;
  await page.getByRole("button", { name: "查看金融学成绩明细" }).click();
  const details = page.getByRole("dialog");
  await expect(details.getByText("暂时无法获取成绩明细")).toBeVisible();
  ready = true;
  await details.getByRole("button", { name: "重试" }).click();
  await expect(details.getByRole("cell", { name: "85" })).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(details).toBeHidden();
});

test("room searches submit only the active time filters on a narrow screen", async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 800 });
  await page.route("**/api/rooms/options", (route) =>
    route.fulfill({
      json: {
        campuses: [{ id: 1, name: "仙林" }],
        room_types: [],
        units: [{ value: "1", name: "第 1 节", time: "08:20" }],
      },
    }),
  );
  await page.route("**/api/rooms/free", (route) => route.fulfill({ json: { rooms: [], count: 0 } }));
  await openAcademic(page);
  await page.getByRole("button", { name: "找自习教室" }).click();
  await expect(page.getByLabel("日期", { exact: true })).toBeVisible();
  await expect(page.getByLabel("开始时间")).toBeHidden();
  await page.getByRole("button", { name: "按周次星期" }).click();
  await expect(page.getByLabel("日期", { exact: true })).toBeHidden();
  await expect(page.getByLabel("开始时间")).toBeHidden();
  const submit = page.getByRole("button", { name: "查询空闲教室" });
  const weekRequest = page.waitForRequest("**/api/rooms/free");
  await submit.click();
  expect((await weekRequest).postDataJSON()).toMatchObject({
    date: null,
    campus_id: 1,
    weeks: [1],
    weekdays: [1],
    units: [1],
    start_time: null,
    end_time: null,
  });
  await expect(page.getByText("没有符合条件的空闲教室")).toBeVisible();
  await page.getByRole("button", { name: "按具体钟点" }).click();
  await expect(page.getByText("没有符合条件的空闲教室")).toBeHidden();
  await page.getByLabel("结束时间").fill("07:00");
  await submit.click();
  await expect(page.getByRole("alert")).toContainText("结束时间应晚于开始时间");
  await page.getByLabel("结束时间").fill("11:00");
  const hourRequest = page.waitForRequest("**/api/rooms/free");
  await submit.click();
  expect((await hourRequest).postDataJSON()).toMatchObject({
    weeks: [],
    weekdays: [],
    units: [],
    start_time: "08:00",
    end_time: "11:00",
  });
  const panel = page.locator(".academic-panel");
  expect(await panel.evaluate((element) => element.scrollWidth <= element.clientWidth)).toBe(true);
});

test("教室课表仅在提交时查教室，切换周次和学期后只显示对应排课", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 650 });
  await page.route("**/api/rooms/options", (route) =>
    route.fulfill({ json: { campuses: [{ id: 2, name: "仙林" }], room_types: [], units: [] } }),
  );
  const rooms = [
    { id: 71, name: "博文楼 101", campus: "仙林", building: "博文楼", seats: 80 },
    { id: 72, name: "博文楼 102", campus: "仙林", building: "博文楼", seats: null },
  ];
  const queries: Record<string, string>[] = [];
  await page.route("**/api/rooms/search?*", (route) => {
    const params = Object.fromEntries(new URL(route.request().url()).searchParams);
    queries.push(params);
    const room = rooms[Number(params.page) - 1];
    return route.fulfill({
      json: { rooms: params.q === "博文楼" ? [room] : [], has_more: params.page === "1" },
    });
  });
  const activity = { weekday: 2, startUnit: 1, endUnit: 2, teachers: ["李老师"] };
  await page.route("**/api/rooms/71/timetable?semester_id=161", (route) =>
    route.fulfill({
      json: {
        current_week: 4,
        week_indices: [3, 4],
        activities: [
          { ...activity, courseName: "金融数学", weekIndexes: [3] },
          { ...activity, courseName: "会计学", weekIndexes: [4] },
        ],
      },
    }),
  );
  await page.route("**/api/rooms/71/timetable?semester_id=160", (route) =>
    route.fulfill({ json: { current_week: null, week_indices: [1], activities: [] } }),
  );
  let ready = false;
  await page.route("**/api/rooms/72/timetable?semester_id=160", (route) =>
    ready
      ? route.fulfill({ json: { activities: [{ ...activity, courseName: "企业管理", weekIndexes: [6] }] } })
      : route.fulfill({ status: 503, json: { detail: "暂时无法查询教室课表" } }),
  );
  await openAcademic(page);
  await page.getByRole("button", { name: "找自习教室" }).click();
  await page.getByRole("button", { name: "教室课表" }).click();
  const dialog = page.getByRole("dialog", { name: "教室课表" });
  const search = dialog.getByRole("searchbox", { name: "教室名称" });
  await search.fill(" 博文楼 ");
  expect(queries).toEqual([]);
  const submit = dialog.getByRole("button", { name: "搜索教室" });
  await submit.click();
  await dialog.getByRole("button", { name: /博文楼 101/ }).click();
  await expect(dialog.getByText("会计学")).toBeVisible();
  const week = dialog.getByRole("combobox", { name: "选择周次" });
  await expect(week).toHaveValue("4");
  await week.selectOption("3");
  await expect(dialog.getByText("会计学")).toBeHidden();
  await expect(dialog.getByText("金融数学")).toBeVisible();
  await dialog.getByLabel("选择学期").selectOption("160");
  await expect(dialog.getByText("金融数学")).toBeHidden();
  await expect(dialog.getByRole("button", { name: /博文楼 101/ })).toBeHidden();
  expect(queries).toEqual([{ q: "博文楼", semester_id: "161", page: "1" }]);
  await submit.click();
  await dialog.getByRole("button", { name: /博文楼 101/ }).click();
  await expect(dialog).toContainText("该学期暂无排课记录");
  await dialog.getByRole("button", { name: "下一页" }).click();
  await dialog.getByRole("button", { name: /博文楼 102/ }).click();
  await expect(dialog.getByRole("button", { name: "下一页" })).toBeDisabled();
  await expect(dialog.getByRole("alert")).toContainText("暂时无法查询教室课表");
  ready = true;
  await dialog.getByRole("button", { name: "重试" }).click();
  await expect(dialog.getByText("企业管理")).toBeVisible();
  await expect(week).toHaveValue("6");
  expect(queries.slice(1)).toEqual([
    { q: "博文楼", semester_id: "160", page: "1" },
    { q: "博文楼", semester_id: "160", page: "2" },
  ]);
  expect(await dialog.locator(".room-timetable").evaluate((el) => el.scrollWidth - el.clientWidth)).toBe(0);
  await search.fill("未知教室");
  await search.press("Enter");
  await expect(dialog.getByText("没有匹配的教室")).toBeVisible();
  await expect(dialog.getByText("企业管理")).toBeHidden();
});

test("教室搜索和课表在需要移动教务验证时均可原地恢复", async ({ page }) => {
  await page.route("**/api/rooms/options", (route) =>
    route.fulfill({ json: { campuses: [{ id: 2, name: "仙林" }], room_types: [], units: [] } }),
  );
  let searches = 0,
    schedules = 0;
  const expired = { status: 428, json: { detail: "学校统一认证已过期" } };
  const room = { id: 87, name: "博远楼 203", campus: "仙林", building: "博远楼", seats: 90 };
  await page.route("**/api/rooms/search?*", (route) =>
    route.fulfill(searches++ ? { json: { rooms: [room], has_more: false } } : expired),
  );
  await page.route("**/api/rooms/87/timetable?semester_id=161", (route) =>
    route.fulfill(schedules++ ? { json: { activities: [] } } : expired),
  );
  await openAcademic(page);
  await page.getByRole("button", { name: "找自习教室" }).click();
  await page.getByRole("button", { name: "教室课表" }).click();
  const dialog = page.getByRole("dialog", { name: "教室课表" });
  await dialog.getByRole("searchbox").fill("博远楼");
  await dialog.getByRole("button", { name: "搜索教室" }).click();
  await expect(dialog.getByRole("alert")).toContainText("今日校园");
  await dialog.getByRole("button", { name: "重试" }).click();
  await dialog.getByRole("button", { name: /博远楼 203/ }).click();
  await expect(dialog.getByRole("alert")).toContainText("统一认证已过期");
  await dialog.getByRole("button", { name: "重试" }).click();
  await expect(dialog).toContainText("该学期暂无排课记录");
  expect([searches, schedules]).toEqual([2, 2]);
});

test("reading a notice updates the unread count and leaves other reminders unread", async ({ page }) => {
  await page.route("**/api/notices", (route) =>
    route.fulfill({
      json: {
        notices: [
          { id: 1, kind: "notice", title: "考试周安排", content: "请核对考场", read: false },
          { id: 1, kind: "notification", title: "课程评价", content: "请按时完成", read: false },
        ],
      },
    }),
  );
  await page.route("**/api/notices/1/read", (route) => route.fulfill({ json: { ok: true } }));
  await openAcademic(page);
  await page.getByRole("button", { name: "教务通知" }).click();
  await expect(page.getByText("未读 2 条")).toBeVisible();
  await page.getByRole("button", { name: "未读 · 考试周安排" }).click();
  await expect(page.getByRole("dialog").getByText("请核对考场")).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(page.getByText("未读 1 条")).toBeVisible();
  await expect(page.getByRole("button", { name: "未读 · 课程评价" })).toBeVisible();
});

test("favorite class schedules can be compared and the comparison follows the selection", async ({
  page,
}) => {
  const classes = [
    { id: 1, name: "金融一班", code: "F01" },
    { id: 2, name: "会计二班", code: "A02" },
  ];
  await page.route("**/api/adminclasses?*", (route) => route.fulfill({ json: { adminclasses: classes } }));
  await page.route("**/api/adminclasses/*/timetable?*", (route) => {
    const id = Number(new URL(route.request().url()).pathname.split("/").at(-2));
    return route.fulfill({
      json: {
        adminclass: classes[id - 1],
        current_week: 4,
        week_indices: [3, 4],
        count: 1,
        activities: [
          {
            courseName: "经济法",
            weekday: 1,
            weekIndexes: [4],
            startUnit: id === 1 ? 1 : 7,
            endUnit: id === 1 ? 6 : 11,
          },
        ],
      },
    });
  });
  await openAcademic(page);
  await page.getByRole("button", { name: "全校班级课表" }).click();
  await page.getByRole("button", { name: /^金融一班/ }).click();
  await expect(page.getByText("经济法")).toBeVisible();
  await page.getByRole("combobox", { name: "选择周次" }).selectOption("3");
  await expect(page.getByText("经济法")).toBeHidden();
  await page.getByRole("button", { name: "收藏班级 金融一班" }).click();
  await page.getByRole("button", { name: "收藏班级 会计二班" }).click();
  await page.getByRole("button", { name: "比较收藏班级" }).click();
  await expect(page.getByText("周一 第 12 节")).toBeVisible();
  await page.getByRole("button", { name: "取消收藏 会计二班" }).click();
  await expect(page.getByText("周一 第 12 节")).toBeHidden();
});

test("failed refresh keeps the current semester but a failed semester switch hides the previous textbooks", async ({
  page,
}) => {
  await page.route("**/api/textbooks?*", (route) => {
    const query = new URL(route.request().url()).searchParams;
    if (query.get("refresh") || query.get("semester_id") === "160") {
      return route.fulfill({ status: 502, json: { detail: "未能同步教材" } });
    }
    return route.fulfill({ json: { textbooks: [{ name: "试验设计与统计分析", isbn: "9780000000000" }] } });
  });
  await openAcademic(page);
  await page.getByRole("button", { name: "我的教材" }).click();
  const book = page.getByText("试验设计与统计分析");
  await expect(book).toBeVisible();
  await page.getByRole("button", { name: "刷新", exact: true }).click();
  await expect(page.getByRole("alert")).toContainText("正在显示上次的数据");
  await expect(book).toBeVisible();
  await page.getByRole("combobox", { name: "选择学期" }).selectOption("160");
  await expect(page.getByText("暂时无法读取数据")).toBeVisible();
  await expect(book).toBeHidden();
});
