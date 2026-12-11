import test from "node:test";
import assert from "node:assert/strict";

import { reorderChoiceIds } from "../../static/js/views/course-selection.js";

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
