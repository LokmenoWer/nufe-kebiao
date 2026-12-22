import type { SelectionPlan } from "../../types";

export const MODES = ["single", "race", "multiple"] as const;
export const MODE_LABELS = { single: "单门模式", race: "并行抢一门", multiple: "多门模式" };

export const RACE_RULE =
  "本地助手 1.6.0 起，首轮按列表顺序对每个志愿提交一次，不等回复，请求可能全部送达。服务器和 1.5.0 版助手分批并行提交。确认选中后不再追加请求。";

export function raceNotice(limit?: number) {
  const prefix = limit && limit > 1 ? `本批次限选 ${limit} 门` : "若批次允许多选";
  return `学校受理顺序可能与志愿顺序不同。${prefix}，可能选中多门，系统不会自动退课。`;
}

export function checkingRaceResult(plan: SelectionPlan) {
  return plan.mode === "race" && Boolean(plan.selected_lesson_id || plan.selected_lesson_ids?.length);
}
