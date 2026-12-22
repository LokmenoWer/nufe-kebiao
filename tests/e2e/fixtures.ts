import { expect, type Page } from "@playwright/test";
import type { Me, Timetable } from "../../web/src/types";

export const student: Me = {
  name: "林知夏",
  student_id: "20260001",
  csrf: "test-session",
  status: "ok",
  current_semester_id: 161,
  cred_mode: "cookie",
  semesters: [
    { id: 161, name: "2026-2027-1" },
    { id: 160, name: "2025-2026-2" },
  ],
  last_success_at: 1794272820,
  next_refresh_at: 1794283800,
  mail: { available: true },
  webvpn: { enabled: false, logged_in: false },
};

export const timetable: Timetable = {
  semester_id: 161,
  semester_name: "2026-2027-1",
  week1_monday: "2026-09-07",
  fetched_at: student.last_success_at,
  activities: [
    ["高等数学", 1, 1, "博观楼 202", "周老师"],
    ["会计学原理", 1, 5, "博文楼 303", "李老师"],
    ["微观经济学", 2, 3, "博文楼 205", "王老师"],
    ["大学英语", 2, 7, "博远楼 106", "郑老师"],
    ["经济法", 3, 1, "博观楼 202", "张老师"],
    ["概率论与数理统计", 3, 5, "博远楼 302", "吴老师"],
    ["大学英语", 4, 3, "博远楼 106", "郑老师"],
    ["体育", 4, 7, "体育馆", "许老师"],
    ["高等数学", 5, 1, "博观楼 202", "周老师"],
    ["金融学", 5, 5, "博文楼 101", "林老师"],
  ].map(([name, weekday, unit, room, teacher]) => {
    const startUnit = Number(unit);
    const [startTime, endTime] = [
      ["08:00", "09:35"],
      ["10:00", "11:35"],
      ["13:30", "15:05"],
      ["15:30", "17:05"],
    ][(startUnit - 1) / 2];
    return {
      courseName: String(name),
      weekday: Number(weekday),
      startUnit,
      endUnit: startUnit + 1,
      startTime,
      endTime,
      teachers: [String(teacher)],
      room: String(room),
      campus: "仙林",
      weekIndexes: Array.from({ length: 16 }, (_, i) => i + 1),
      credits: 3,
    };
  }),
};

export async function openWorkspace(page: Page) {
  await page.route("**/api/me", (route) => route.fulfill({ json: student }));
  await page.route("**/api/timetable?*", (route) => route.fulfill({ json: timetable }));
  await page.goto("/");
  await expect(page.locator(".schedule-page")).toBeVisible();
}
