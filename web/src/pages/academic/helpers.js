// @ts-check
import { WEEKDAY_LONG } from "../../lib/time.js";

// NUFE publishes timestamps with a +08:00 offset. Count local calendar days, not 24-hour intervals.
const SCHOOL_OFFSET = 8 * 3_600_000;
const DAY = 86_400_000;

/** @param {number} [now] */
export function schoolDate(now = Date.now()) {
  return new Date(now + SCHOOL_OFFSET).toISOString().slice(0, 10);
}

/** @param {string | null} start @param {number} [now] */
export function examCountdown(start, now = Date.now()) {
  const time = start ? Date.parse(start) : NaN;
  if (!Number.isFinite(time)) return "时间待定";
  const days = Math.floor((time + SCHOOL_OFFSET) / DAY) - Math.floor((now + SCHOOL_OFFSET) / DAY);
  if (days < 0) return "请刷新安排";
  return days === 0 ? "今天考试" : `还有 ${days} 天`;
}

/** @param {{published: boolean; passed: boolean}} grade */
export function gradeStatus(grade) {
  if (!grade.published) return "未发布";
  return grade.passed ? "通过" : "未通过";
}

/** @param {unknown} value */
function csvField(value) {
  const text = String(value ?? "");
  // Keep user-facing course names as text when a spreadsheet opens the file.
  const prefix = typeof value === "string" && /^\s*[=+@-]/.test(text) ? "'" : "";
  return `"${prefix}${text.replaceAll('"', '""')}"`;
}

/** @param {import("./Grades").Grade[]} grades */
export function gradesCsv(grades) {
  const rows = grades.map((item) =>
    [
      item.course_code,
      item.course_name,
      item.lesson_code,
      item.credits,
      item.published ? item.grade : "",
      item.published ? item.grade_point : "",
      gradeStatus(item),
      item.course_property,
    ]
      .map(csvField)
      .join(","),
  );
  return ["课程代码,课程名称,教学班,学分,成绩,绩点,是否通过,课程属性", ...rows].join("\r\n");
}

/** @param {{activities: import("../../types").Activity[]}[]} tables @param {number} week */
export function commonFreeSlots(tables, week) {
  const busy = WEEKDAY_LONG.map(() => new Set());
  const last = tables.some((table) => table.activities.some((a) => a.endUnit === 13)) ? 13 : 12;
  for (const table of tables) {
    for (const activity of table.activities) {
      if (!activity.weekIndexes.includes(week)) continue;
      for (let unit = Math.max(1, activity.startUnit); unit <= Math.min(last, activity.endUnit); unit++) {
        busy[activity.weekday - 1]?.add(unit);
      }
    }
  }
  const units = Array.from({ length: last }, (_, i) => i + 1);
  return WEEKDAY_LONG.map((day, index) => ({
    day,
    free: units.filter((unit) => !busy[index].has(unit)),
  })).filter((item) => item.free.length);
}
