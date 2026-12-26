import assert from "node:assert/strict";
import test from "node:test";
import {
  commonFreeSlots,
  examCountdown,
  gradesCsv,
  schoolDate,
} from "../../web/src/pages/academic/helpers.js";

test("exam dates follow the campus calendar across midnight", () => {
  const exam = "2027-01-01T09:00:00+08:00";
  const midnight = Date.parse("2026-12-31T16:00:00Z");
  assert.equal(schoolDate(midnight), "2027-01-01");
  assert.equal(examCountdown(exam, midnight - 1), "还有 1 天");
  assert.equal(examCountdown(exam, midnight), "今天考试");
  assert.equal(examCountdown(null, midnight), "时间待定");
  assert.equal(examCountdown("bad", midnight), "时间待定");
});

test("the CSV distinguishes missing grades from failed courses and escapes text cells", () => {
  const grade = {
    course_code: "001",
    course_name: '计量,"经济学"',
    lesson_code: "=A1",
    credits: 2,
    grade: 0,
    grade_point: 0,
    passed: false,
    course_property: "必修",
  };
  const [header, pending, failed] = gradesCsv([
    { ...grade, published: false },
    { ...grade, published: true },
  ]).split("\r\n");
  assert.equal(header.split(",").length, 8);
  assert.equal(pending, `"001","计量,""经济学""","'=A1","2","","","未发布","必修"`);
  assert.match(failed, /"0","0","未通过"/);
});

test("common free slots exclude any selected class and only consider the selected week", () => {
  const activity = { weekday: 1, startUnit: 1, endUnit: 3, weekIndexes: [4] };
  const tables = [
    { activities: [activity, { ...activity, weekday: 7, endUnit: 12 }] },
    {
      activities: [
        { ...activity, startUnit: 3, endUnit: 11 },
        { ...activity, startUnit: 12, endUnit: 12, weekIndexes: [1] },
      ],
    },
  ];
  const slots = commonFreeSlots(tables, 4);
  assert.equal(slots.length, 6);
  assert.deepEqual(slots[0], { day: "周一", free: [12] });
  assert.equal(slots[1].free.length, 12);
  assert.equal(commonFreeSlots(tables, 5).length, 7);
});

test("共同空档保留学校发布的第 13 节并扣除晚间课程", () => {
  const tables = [{ activities: [{ weekday: 1, startUnit: 11, endUnit: 13, weekIndexes: [19] }] }];
  assert.equal(commonFreeSlots(tables, 19)[0].free.at(-1), 10);
  assert.equal(commonFreeSlots(tables, 19)[1].free.at(-1), 13);
  assert.equal(commonFreeSlots(tables, 18)[0].free.at(-1), 13);
});
