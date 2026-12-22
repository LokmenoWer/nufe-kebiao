import test from "node:test";
import assert from "node:assert/strict";
import { filterLessons, seatStatus, updateCounts } from "../../web/src/pages/selection/lessons.js";

const lessons = [
  {
    id: 41,
    name: "写作",
    course_name: "大学写作",
    code: "CN-102",
    campus: "仙林",
    teachers: ["张老师"],
    selected_count: 0,
    limit_count: 3,
  },
  { id: 42, name: "写作", time: "周四下午", selected_count: 5, limit_count: 5 },
  { id: 43, name: "经济学", selected_count: null, limit_count: null },
];

test("余量未知时不显示为已满或有空位", () => {
  assert.equal(seatStatus(lessons[0]), "available");
  assert.equal(seatStatus(lessons[1]), "full");
  assert.equal(seatStatus(lessons[2]), "unknown");
  assert.equal(seatStatus({ selected_count: null, limit_count: 5 }), "unknown");
  assert.equal(seatStatus({ selected_count: 1, limit_count: null }), "unknown");
  assert.equal(seatStatus({ selected_count: 1, limit_count: 0 }), "unknown");
  assert.equal(seatStatus({ selected_count: 11, limit_count: 10 }), "full");
});

test("关键词支持跨字段筛选，余量过滤不会把未知人数当成空位", () => {
  assert.equal(filterLessons(lessons, " ", false), lessons);
  assert.deepEqual(filterLessons(lessons, "大学  cn-10 仙林 张", false), [lessons[0]]);
  assert.deepEqual(filterLessons(lessons, "周四 写作", false), [lessons[1]]);
  assert.deepEqual(filterLessons(lessons, "", true), [lessons[0]]);
  assert.deepEqual(filterLessons(lessons, "周四", true), []);
});

test("人数更新只覆盖实际返回的教学班，保留 0 和 null 的区别", () => {
  const next = updateCounts(lessons, { 41: null, 42: 0, 77: 40 });
  assert.equal(next[0].selected_count, null);
  assert.equal(next[1].selected_count, 0);
  assert.equal(next[2], lessons[2]);
  assert.equal(lessons[0].selected_count, 0);
  assert.equal(updateCounts(lessons, { 41: 0, 42: 5, 43: null }), lessons);
});
