import test from "node:test";
import assert from "node:assert/strict";

import { pendingLessonIds, planPollDelay, reorderChoiceIds, selectionPlanBody } from "../../web/src/lib/selection.js";

test("并行抢一门保留志愿顺序，禁止继承单门模式的自动退课授权", () => {
  const turn = { id: 4, student_id: 9 };
  assert.deepEqual(selectionPlanBody(turn, [3, 1, 2], "race", true), {
    student_id: 9, turn_id: 4, lesson_ids: [3, 1, 2], mode: "race", monitor_first: false, auto_drop: false,
  });
  assert.equal(selectionPlanBody(turn, [3], "race", false), null);
  assert.equal(selectionPlanBody(turn, Array.from({ length: 11 }, (_, i) => i + 1), "race", false), null);
  assert.equal(selectionPlanBody(turn, [3], "single", true).auto_drop, true);
  assert.equal(selectionPlanBody(turn, [3], "multiple", true).monitor_first, false);
});

test("计划区分多项待确认请求和旧版单个请求", () => {
  assert.deepEqual(pendingLessonIds({ pending_lesson_ids: [2, 4], pending_lesson_id: 2 }), [2, 4]);
  assert.deepEqual(pendingLessonIds({ pending_lesson_id: 3 }), [3]);
  assert.deepEqual(pendingLessonIds({ pending_lesson_id: null }), []);
});

test("计划首次开放时开始刷新，执行中继续刷新，结束后停止", () => {
  const scheduled = { status: "scheduled", start_at: 120, end_at: 300 };
  assert.equal(planPollDelay([scheduled], 100), 20000);
  assert.equal(planPollDelay([scheduled], 120), 2000);
  assert.equal(planPollDelay([scheduled, { status: "running" }], 100), 2000);
  assert.equal(planPollDelay([scheduled, { status: "success" }], 301), null);
});

test("拖拽插入支持目标前后落点", () => {
  assert.deepEqual(reorderChoiceIds(["A", "B", "C", "D"], "A", "C", false, "insert"), ["B", "A", "C", "D"]);
  assert.deepEqual(reorderChoiceIds(["A", "B", "C", "D"], "A", "C", true, "insert"), ["B", "C", "A", "D"]);
});

test("拖拽互换只交换来源与目标", () => {
  assert.deepEqual(reorderChoiceIds(["A", "B", "C", "D"], "A", "C", false, "swap"), ["C", "B", "A", "D"]);
  assert.deepEqual(reorderChoiceIds(["A", "B", "C", "D"], "C", "A", true, "swap"), ["C", "B", "A", "D"]);
});

test("无效或原地拖放不改变顺序", () => {
  const original = ["A", "B", "C", "D"];
  assert.deepEqual(reorderChoiceIds(original, "A", "A", false, "swap"), original);
  assert.deepEqual(reorderChoiceIds(original, "missing", "C", true, "insert"), original);
  assert.deepEqual(original, ["A", "B", "C", "D"]);
});
