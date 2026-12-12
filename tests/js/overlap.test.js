import assert from "node:assert/strict";
import test from "node:test";

import { layoutItems, layoutTimeline, timeBoundaries } from "../../web/src/lib/overlap.js";

const item = (start, end, name = "") => ({ start, end, name });

test("不重叠的课程各自占满整列", () => {
  const result = layoutItems([item(0, 60, "a"), item(60, 120, "b")]);
  assert.deepEqual(result.map((x) => [x.name, x.lane, x.lanes]), [["a", 0, 1], ["b", 0, 1]]);
});

test("重叠的课程分道", () => {
  const result = layoutItems([item(0, 60, "a"), item(30, 90, "b")]);
  assert.equal(result[0].lanes, 2);
  assert.equal(result[1].lanes, 2);
  assert.deepEqual(result.map((x) => x.lane).sort(), [0, 1]);
});

test("链式重叠使用最少车道", () => {
  const result = layoutItems([item(0, 60, "a"), item(30, 90, "b"), item(70, 120, "c")]);
  assert.equal(result.find((x) => x.name === "a").lane, 0);
  assert.equal(result.find((x) => x.name === "b").lane, 1);
  assert.equal(result.find((x) => x.name === "c").lane, 0);
  assert.ok(result.every((x) => x.lanes === 2));
});

test("不同时间段分开计算车道", () => {
  const result = layoutItems([
    item(0, 60, "a"), item(20, 50, "b"), item(120, 180, "c"), item(150, 190, "d"),
  ]);
  const byName = Object.fromEntries(result.map((x) => [x.name, x]));
  assert.equal(byName.a.lanes, 2);
  assert.equal(byName.b.lanes, 2);
  assert.equal(byName.c.lanes, 2);
  assert.equal(byName.d.lanes, 2);
  assert.equal(byName.c.lane, 0);
});

test("零长度课程至少有 1 分钟高度", () => {
  const [only] = layoutItems([item(500, 500, "x")]);
  assert.equal(only.start, 500);
  assert.equal(only.end, 501);
});

test("输入为空时返回空数组", () => {
  assert.deepEqual(layoutItems([]), []);
  assert.deepEqual(layoutItems(null), []);
});

test("时间布局为详细卡片撑出最小高度并后移后续课程", () => {
  const timeline = layoutTimeline([item(480, 525), item(525, 570)], 480, 600, { ppm: 1, minHeight: 70, gap: 5 });
  assert.equal(timeline.at(480), 0);
  assert.equal(timeline.at(525), 75);
  assert.equal(timeline.at(570), 150);
  assert.equal(timeline.at(600), 180);
});

test("时间布局不截短长课程，并为跨天课程使用共同时间坐标", () => {
  const timeline = layoutTimeline([
    item(480, 615, "long"), item(480, 525, "short-a"), item(480, 525, "short-b"),
  ], 480, 720, { ppm: 1, minHeight: 70, gap: 5 });
  assert.ok(timeline.at(615) - timeline.at(480) >= 135);
  assert.equal(timeline.at(525) - timeline.at(480), 75);
  assert.equal(timeline.at(720), 270);
  assert.ok(timeline.at(540) > timeline.at(525));
});

test("同屏网格时间边界包含课程起止、整点和当前时间", () => {
  assert.deepEqual(timeBoundaries([item(485, 545), item(600, 660)], 480, 720, 630), [
    480, 485, 540, 545, 600, 630, 660, 720,
  ]);
});

test("同屏网格时间边界去重并忽略范围外的时间", () => {
  assert.deepEqual(timeBoundaries([item(480, 540), item(480, 540)], 480, 600, 800), [480, 540, 600]);
  assert.deepEqual(timeBoundaries([], 480, 600), [480, 540, 600]);
});
