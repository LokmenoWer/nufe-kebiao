import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";
import vm from "node:vm";

const ctx = { console };
ctx.globalThis = ctx;
const source = fs.readFileSync(new URL("../../scriptable/nufe-kebiao-widget.js", import.meta.url), "utf8");
vm.runInNewContext(source.replace("__SCRIPT_VERSION__", "sha-test"), ctx);
const W = ctx.__nufeWidget;

const NOW = Date.UTC(2026, 11, 12, 0, 0); // 2026-12-12 08:00 +08
const exam = {
  course: "测试期末", type: "期末", start_at: "2026-12-13T08:40:00+08:00",
  end_at: "2026-12-13T10:40:00+08:00", time: "2026-12-13 08:40~10:40",
  campus: "仙林校区", room: "A101", seat_no: 12,
};

test("考试信息进入小组件模型和本机提醒", () => {
  const payload = { status: "ok", today: { lessons: [] }, next_exam: exam };
  assert.equal(W.examInfo(payload).course, "测试期末");
  const plan = W.reminderPlan(payload, W.shanghaiNow(NOW), 30, "https://kebiao.example/");
  assert.equal(plan.length, 1);
  assert.match(plan[0].id, /^nufe-kb-exam-/);
  assert.match(plan[0].title, /测试期末/);
  assert.match(plan[0].body, /座位 12/);
  assert.equal(plan[0].when, Date.parse(exam.start_at) - 30 * 60000);
});

test("考试提醒超出一周不提前排入", () => {
  const payload = { next_exam: { ...exam, start_at: "2027-02-01T08:40:00+08:00" } };
  assert.equal(W.reminderPlan(payload, W.shanghaiNow(NOW), 30, "").length, 0);
});
