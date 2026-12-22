import { expect, test, type Page } from "@playwright/test";
import { openWorkspace } from "./fixtures";

const turn = {
  id: 101,
  student_id: 23,
  name: "秋季选修课",
  limit_count: 1,
  start_at: 2100000000,
  end_at: 2100086400,
};
const lessons = [
  {
    id: 41,
    name: "宏观经济学",
    code: "EC-101",
    campus: "仙林",
    teachers: ["李老师"],
    selected_count: null,
    limit_count: 30,
  },
  {
    id: 42,
    name: "会计学",
    code: "AC-102",
    campus: "仙林",
    teachers: ["陈老师"],
    selected_count: null,
    limit_count: 25,
  },
];

async function openSelection(page: Page, failCatalog = () => false) {
  const saved: unknown[] = [];
  await page.route("**/api/course-selection/**", (route) => {
    const request = route.request();
    const { pathname, searchParams } = new URL(request.url());
    const list = { plans: [], server_time: 1800000000 };
    if (pathname.endsWith("/turns")) return route.fulfill({ json: { ...list, turns: [turn] } });
    if (pathname.endsWith("/plans") && request.method() === "GET") return route.fulfill({ json: list });
    if (pathname.endsWith("/lessons")) {
      if (failCatalog()) {
        return route.fulfill({ status: 503, json: { detail: "教学班读取超时" } });
      }
      const scope = searchParams.get("scope") || "plan";
      return route.fulfill({
        json: {
          lessons: [lessons[scope === "plan" ? 0 : 1]],
          tabs: [
            { id: "plan", label: "方案内课程" },
            { id: "public", label: "公选课" },
          ],
          active_scope: scope,
          total: 1,
          truncated: false,
        },
      });
    }
    if (pathname.endsWith("/lesson-counts")) {
      const id = searchParams.get("lesson_ids") || "";
      return route.fulfill({ json: { counts: { [id]: id === "41" ? 30 : 15 } } });
    }
    if (pathname.endsWith("/plans") && request.method() === "PUT") {
      const body = request.postDataJSON();
      saved.push(body);
      return route.fulfill({
        json: {
          ...body,
          id: 9,
          turn_name: turn.name,
          status: "scheduled",
          start_at: turn.start_at,
          end_at: turn.end_at,
          lessons: body.lesson_ids.map((id: number) => lessons.find((item) => item.id === id)),
        },
      });
    }
    if (pathname.endsWith("/assistant")) return route.fulfill({ json: { enabled: false, features: [] } });
    return route.abort();
  });
  await openWorkspace(page);
  await page
    .getByRole("navigation")
    .getByRole("button", { name: /抢课/ })
    .filter({ visible: true })
    .first()
    .click();
  await page.getByRole("combobox", { name: "选课批次" }).selectOption({ label: turn.name });
  return saved;
}

test("相同数量的分类独立更新人数，跨分类调整志愿后确认保存", async ({ page }) => {
  const saved = await openSelection(page);
  await expect(page.getByText("已选 30 / 30 · 已满")).toBeVisible();
  await page.getByRole("checkbox", { name: "仅看有余量" }).check();
  await expect(page.getByText("没有匹配的课程")).toBeVisible();
  await page.getByRole("button", { name: "清除筛选" }).click();
  await page.getByRole("checkbox", { name: "有空位时自动换到第一志愿" }).check();
  await page.getByRole("button", { name: "并行抢一门" }).click();
  await page.getByRole("button", { name: "加入 宏观经济学" }).click();
  await expect(page.getByRole("button", { name: /至少需要 2 个志愿/ })).toBeDisabled();
  await page.getByRole("button", { name: "公选课" }).click();
  await expect(page.getByText("已选 15 / 25")).toBeVisible();
  await page.getByRole("button", { name: "加入 会计学" }).click();
  await page.getByRole("button", { name: "上移 会计学" }).click();
  await page.getByRole("button", { name: "保存抢课计划" }).click();
  const dialog = page.getByRole("alertdialog");
  await expect(dialog).toContainText("系统不会自动退课");
  expect(saved).toHaveLength(0);
  await dialog.getByRole("button", { name: "保存并行计划" }).click();
  await expect(page.getByText("等待选课开放")).toBeVisible();
  expect(saved).toEqual([
    {
      student_id: turn.student_id,
      turn_id: turn.id,
      lesson_ids: [42, 41],
      mode: "race",
      monitor_first: false,
      auto_drop: false,
    },
  ]);
});

test("手机上可以重试课程列表，切换助手后保留志愿和搜索", async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 812 });
  let unavailable = true;
  await openSelection(page, () => unavailable);
  await expect(page.getByText("教学班读取超时")).toBeVisible();
  unavailable = false;
  await page.getByRole("button", { name: "重新读取" }).click();
  await page.getByRole("searchbox").fill("仙林 李老师");
  await page.getByRole("button", { name: "加入 宏观经济学" }).click();
  await page.getByRole("button", { name: /查看志愿/ }).click();
  await expect(page.getByRole("region", { name: /志愿顺序/ })).toBeFocused();
  await expect(page.getByRole("button", { name: "网络设置" })).toBeVisible();
  await page.getByRole("tab", { name: "本地助手" }).click();
  await expect(page.getByText("尚未配对本地助手")).toBeVisible();
  await page.getByRole("tab", { name: "本地助手" }).press("ArrowLeft");
  await expect(page.getByRole("searchbox")).toHaveValue("仙林 李老师");
  await expect(page.getByRole("button", { name: "移除 宏观经济学" })).toBeVisible();
  expect(await page.locator(".selection-page").evaluate((node) => node.scrollWidth <= node.clientWidth)).toBe(
    true,
  );
});

test("取消计划后，较早发出的批次刷新不能复原它", async ({ page }) => {
  await openSelection(page);
  await page.getByRole("button", { name: "加入 宏观经济学" }).click();
  await page.getByRole("button", { name: "保存抢课计划" }).click();
  const cancel = page.getByRole("button", { name: "取消计划", exact: true });
  await expect(cancel).toBeVisible();

  const old = {
    plans: [
      {
        id: 9,
        status: "scheduled",
        turn_id: turn.id,
        turn_name: turn.name,
        mode: "single",
        lessons: [lessons[0]],
        start_at: turn.start_at,
        end_at: turn.end_at,
      },
    ],
    server_time: 1800000001,
  };
  let finish!: () => void;
  const pending = new Promise<void>((resolve) => {
    finish = resolve;
  });
  await page.route("**/api/course-selection/turns", async (route) => {
    await pending;
    await route.fulfill({ json: { ...old, turns: [turn] } });
  });
  await page.route("**/api/course-selection/plans", (route) => route.fulfill({ json: old }));
  await page.route("**/api/course-selection/plans/9/cancel", (route) =>
    route.fulfill({ json: { ok: true } }),
  );
  await page.getByRole("button", { name: "刷新批次" }).click();
  await expect(page.getByRole("button", { name: "正在刷新批次" })).toBeDisabled();
  await cancel.click();
  await page.getByRole("alertdialog").getByRole("button", { name: "取消计划" }).click();
  await expect(page.getByText("还没有志愿")).toBeVisible();
  finish();
  await expect(page.getByRole("button", { name: "刷新批次" })).toBeEnabled();
  await expect(cancel).toHaveCount(0);
  await expect(page.getByRole("button", { name: "加入 宏观经济学" })).toBeEnabled();
});
