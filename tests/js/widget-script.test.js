import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";
import vm from "node:vm";

import { runWidgetScript } from "./scriptable-shim.js";

// 纯逻辑：脚本在没有 ListWidget 的环境里只导出函数
const ctx = { console };
ctx.globalThis = ctx;
const SOURCE = fs.readFileSync(new URL("../../scriptable/nufe-kebiao-widget.js", import.meta.url), "utf8");
vm.runInNewContext(SOURCE.replace("__SCRIPT_VERSION__", "sha-000000000001"), ctx);
const W = ctx.__nufeWidget;

// 2026-10-26（周一）10:30 北京时间
const NOW = Date.UTC(2026, 9, 26, 2, 30);
// 南财的节次表：开始 / 结束时间 → 第几节。L() 按它填 units，和服务器下发的一样；表里没有的时间就不写节次
const UNIT_START = { "08:20": 1, "09:05": 2, "10:00": 3, "10:45": 4, "11:30": 5, "13:30": 6, "14:15": 7, "15:10": 8, "15:55": 9, "16:45": 10, "18:30": 11, "19:15": 12, "20:05": 13 };
const UNIT_END = { "09:00": 1, "09:45": 2, "10:40": 3, "11:25": 4, "12:15": 5, "14:10": 6, "14:55": 7, "15:50": 8, "16:35": 9, "17:25": 10, "19:10": 11, "20:00": 12, "20:50": 13 };
const unitsOf = (start, end) => {
  const a = UNIT_START[start];
  const b = UNIT_END[end];
  return a && b ? (a === b ? `${a}` : `${a}–${b}`) : "";
};
const L = (name, start, end, room = "A101", color = "#4b63e0") => ({ name, start, end, room, units: unitsOf(start, end), teachers: "教师A", color });
const day = (date, weekday, lessons, week = 8) => ({ date, weekday, week, lessons });
// 起止时间写全了：一行（“08:20–09:45”）或两行（“08:20–\n09:45”）都算
const hasTime = (texts, start, end) => texts.some((x) => x.startsWith(start) && x.includes(end));
const PAYLOAD = {
  v: 1,
  status: "ok",
  semester: "2026-2027-1",
  semester_id: 161,
  updated_at: NOW / 1000 - 3600,
  script_version: "sha-000000000001",
  term: { first_day: "2026-09-07", last_day: "2027-01-08" },
  today: day("2026-10-26", 1, [
    L("高等数学", "08:20", "09:45"), L("概率论", "10:00", "12:15", "B202", "#0f8b8d"),
    L("大学英语", "14:15", "16:35"), L("微观经济学", "18:30", "20:50"),
  ]),
  tomorrow: day("2026-10-27", 2, [L("宏观经济学", "10:00", "12:15", "德经楼Z1-101")]),
  week: {
    week: 8,
    monday: "2026-10-26",
    days: [
      day("2026-10-26", 1, [L("高等数学", "08:20", "09:45"), L("概率论", "10:00", "12:15")]),
      day("2026-10-27", 2, [L("宏观经济学", "10:00", "12:15")]),
      day("2026-10-28", 3, []), day("2026-10-29", 4, []), day("2026-10-30", 5, [L("金融学", "13:30", "14:55")]),
      day("2026-10-31", 6, []), day("2026-11-01", 7, []),
    ],
  },
  next_week: {
    week: 9,
    monday: "2026-11-02",
    days: [
      day("2026-11-02", 1, [L("高等数学", "08:20", "09:45")], 9), day("2026-11-03", 2, [], 9),
      day("2026-11-04", 3, [], 9), day("2026-11-05", 4, [], 9), day("2026-11-06", 5, [], 9),
      day("2026-11-07", 6, [], 9), day("2026-11-08", 7, [], 9),
    ],
  },
};

test("参数解析与尺寸兜底", () => {
  assert.equal(W.parseMode("", "medium"), "today");
  assert.equal(W.parseMode("明天", "medium"), "tomorrow");
  assert.equal(W.parseMode(" WEEK ", "large"), "week");
  assert.equal(W.parseMode("本周", "small"), "today"); // 小号放不下一周
  assert.equal(W.parseMode("week", "accessoryRectangular"), "today");
  assert.equal(W.parseMode("乱填", "large"), "today");
});

test("北京时间与课程状态", () => {
  const now = W.shanghaiNow(NOW);
  assert.equal(now.date, "2026-10-26");
  assert.equal(now.minutes, 10 * 60 + 30);
  assert.equal(now.weekday, 1);
  const states = W.annotate(PAYLOAD.today.lessons, now.minutes).map((l) => l.state);
  assert.deepEqual(states, ["past", "live", "next", "later"]);
});

test("今天：只列还没上完的；上完了预告明天", () => {
  const plan = W.buildPlan(PAYLOAD, "today", W.shanghaiNow(NOW));
  assert.deepEqual(plan.lessons.map((l) => l.name), ["概率论", "大学英语", "微观经济学"]);
  const evening = W.buildPlan(PAYLOAD, "today", W.shanghaiNow(Date.UTC(2026, 9, 26, 13, 0))); // 21:00
  assert.equal(evening.lessons.length, 0);
  assert.equal(evening.empty, "今天的课都上完了");
  assert.equal(evening.preview.lessons[0].name, "宏观经济学");
});

test("缓存跨过午夜：明天变今天；更旧就不显示过期的课", () => {
  const nextDay = W.shanghaiNow(Date.UTC(2026, 9, 27, 1, 0)); // 10-27 09:00
  const plan = W.buildPlan(PAYLOAD, "today", nextDay);
  assert.equal(plan.day.date, "2026-10-27");
  assert.equal(plan.lessons[0].name, "宏观经济学");
  const stale = W.buildPlan(PAYLOAD, "today", W.shanghaiNow(Date.UTC(2026, 9, 29, 1, 0)));
  assert.equal(stale.lessons.length, 0);
  assert.match(stale.empty, /过旧/);
});

test("周末：今天明天都没课时预告下次上课", () => {
  const sat = W.shanghaiNow(Date.UTC(2026, 9, 31, 2, 0)); // 10-31 周六 10:00
  const payload = {
    ...PAYLOAD,
    today: day("2026-10-31", 6, []),
    tomorrow: day("2026-11-01", 7, []),
    upcoming: day("2026-11-02", 1, [L("高等数学", "08:20", "09:45")], 9),
  };
  const plan = W.buildPlan(payload, "today", sat);
  assert.equal(plan.empty, "今天没有课");
  assert.equal(plan.preview.title, "下次上课 · 周一 11/2");
  assert.equal(plan.preview.lessons[0].state, "later");
  const tmr = W.buildPlan(payload, "tomorrow", sat);
  assert.equal(tmr.empty, "明天没有课");
  assert.equal(tmr.preview.title, "下次上课 · 周一 11/2");
});

test("下次刷新：最近的上下课时刻，最多 30 分钟；正在更新则大约 2 分钟", () => {
  const now = W.shanghaiNow(NOW);
  assert.equal(W.nextRefreshMs(PAYLOAD, now), NOW + 30 * 60000); // 12:15 下课还远，30 分钟后先刷一次
  const near = W.shanghaiNow(Date.UTC(2026, 9, 26, 4, 10)); // 12:10，12:15 下课
  assert.equal(W.nextRefreshMs(PAYLOAD, near), near.ms + 5 * 60000);
  assert.equal(W.nextRefreshMs({ ...PAYLOAD, refresh: { pending: true } }, now), NOW + 2 * 60000);
  // 下课更近时仍以下课为准
  const almost = W.shanghaiNow(Date.UTC(2026, 9, 26, 4, 14)); // 12:14
  assert.equal(W.nextRefreshMs({ ...PAYLOAD, refresh: { pending: true } }, almost), almost.ms + 60 * 1000);
});

test("本周：没有周末课时只显示 5 天，今天高亮", () => {
  const cols = W.weekColumns(PAYLOAD.week, W.shanghaiNow(NOW));
  assert.equal(cols.length, 5);
  assert.equal(cols[0].isToday, true);
  assert.equal(cols[0].lessons[0].state, "past");
  assert.equal(cols[1].lessons[0].state, "later");
});

test("周视图按节次排：每节一样高，课画在自己的起止节上，开始时间相近的课不再并成一行", () => {
  const cols = [
    { lessons: [L("高等数学", "08:20", "09:45"), L("概率论", "10:00", "12:15")], cancelled: [] },    // 1–2、3–5 节
    { lessons: [L("线性代数", "09:05", "12:15"), L("金融学", "14:15", "16:35")], cancelled: [] },    // 2–5、7–9 节
    { lessons: [L("经济法", "13:30", "14:55")], cancelled: [L("讲座", "18:30", "20:00")] },          // 6–7、11–12 节
  ];
  const g = W.gridLayout(cols, 300, { scale: "unit" });
  assert.equal(g.scale, "unit");
  // 用到 1–9、11–12 节：午休（5→6）和傍晚（9→11）各断开 6pt
  const u = (300 - 2 * 6) / 11;
  const near = (a, b) => Math.abs(a - b) < 1e-6;
  assert.ok(near(g.cols[0][0].top, 0) && near(g.cols[0][0].height, 2 * u));
  assert.ok(near(g.cols[0][1].top, 2 * u) && near(g.cols[0][1].height, 3 * u));  // 3 节课是 2 节课的 1.5 倍高
  assert.ok(near(g.cols[1][0].top, u));                                            // 09:05 从第 2 节画起，不和 08:20 挤一行
  assert.ok(near(g.cols[1][1].top, 6 * u + 6));                                    // 14:15 是第 7 节
  assert.ok(near(g.cols[2][1].top + g.cols[2][1].height, 300));
  assert.equal(g.cols[2][1].kind, "cancelled");
  // 时间轴写的是每节课真实的开始时间
  assert.deepEqual([...g.labels.map((l) => l.text)], ["08:20", "09:05", "10:00", "13:30", "14:15", "18:30"]);
  assert.deepEqual([...g.labels.map((l) => l.unit)], [1, 2, 3, 6, 7, 11]);
  assert.ok(g.cols.flat().every((it) => it.labeled));
  // 同一个上午的两节课都画出来；只有时间真重叠才记“+1”
  assert.ok(g.cols[0].length === 2 && g.cols[0].every((it) => it.more === 0));
  const clash = W.gridLayout([{ lessons: [L("甲", "10:00", "12:15"), L("乙", "10:00", "11:25")], cancelled: [] }], 200, { scale: "unit" });
  assert.equal(clash.cols[0].length, 1);
  assert.equal(clash.cols[0][0].more, 1);
  assert.equal(W.gridLayout([], 300, { scale: "unit" }).labels.length, 0);
});

test("节次缺失：按同一周别的课补上；补不上就整张表按真实时间排", () => {
  const known = { lessons: [L("高等数学", "08:20", "09:45")], cancelled: [] };
  const filled = W.gridLayout([known, { lessons: [{ ...L("英语", "08:20", "09:45"), units: "" }], cancelled: [] }], 100, { scale: "unit" });
  assert.equal(filled.scale, "unit");
  const odd = W.gridLayout([known, { lessons: [{ ...L("讲座", "08:40", "09:30"), units: "" }], cancelled: [] }], 100, { scale: "unit" });
  assert.equal(odd.scale, "time");
  assert.deepEqual([...W.unitRange({ units: "3–5" })], [3, 5]);
  assert.deepEqual([...W.unitRange({ units: "6" })], [6, 6]);
  assert.equal(W.unitRange({ units: "" }), null);
});

test("铺满模式：高度按时长，午休 / 傍晚压成小间隔，跨大节的课不被截断", () => {
  const cols = [
    { lessons: [{ name: "无人机", start: "08:00", end: "11:25" }], cancelled: [] },        // 1–4 节
    { lessons: [{ name: "神经网络", start: "09:50", end: "12:15" }, { name: "撞课", start: "10:00", end: "11:00" }], cancelled: [] },
    { lessons: [{ name: "组会", start: "14:00", end: "15:35" }], cancelled: [{ name: "讲座", start: "18:30", end: "20:05" }] },
  ];
  const { labels, cols: out } = W.gridLayout(cols, 300, { scale: "time" });
  // 三段：08:00–12:15（255 分钟）、14:00–15:35、18:30–20:05（各 95 分钟），中间两道 6pt 间隔
  const scale = (300 - 2 * 6) / (255 + 95 + 95);
  const near = (a, b) => Math.abs(a - b) < 1e-6;
  assert.ok(near(out[0][0].top, 0) && near(out[0][0].height, 205 * scale));  // 3 小时 25 分钟的课整块画出
  assert.ok(near(out[1][0].top, 110 * scale) && out[1][0].more === 1 && out[1].length === 1);
  assert.ok(near(out[2][0].top, 255 * scale + 6));                            // 午休只占 6pt
  assert.equal(out[2][1].kind, "cancelled");
  assert.ok(near(out[2][1].top + out[2][1].height, 300));                    // 铺到底
  // 时间轴：挨得太近的标签省掉（09:50 和 10:00 只留一个）；省掉的那节课卡片上自己写时间
  assert.deepEqual([...labels.map((l) => l.text)], ["08:00", "09:50", "14:00", "18:30"]);
  assert.equal(out[1][0].labeled, true);
  // 节次缺失的课在“按节次”下也退成按时间
  assert.equal(W.gridLayout(cols, 300, { scale: "unit" }).scale, "time");
  assert.equal(W.gridLayout([{ lessons: [], cancelled: [] }], 300).labels.length, 0);
});

test("按机型估小组件尺寸", () => {
  const size = (w, h, f) => ({ ...W.widgetSizeFor({ w, h }, f) });
  assert.deepEqual(size(393, 852, "large"), { w: 338, h: 354 });
  assert.deepEqual(size(852, 393, "medium"), { w: 338, h: 158 });  // 横屏也认
  assert.deepEqual(size(430, 932, "large"), { w: 364, h: 382 });
  assert.deepEqual(size(360, 780, "large"), { w: 329, h: 345 });   // mini
  assert.deepEqual(size(420, 912, "large"), { w: 357, h: 374 });   // 没见过的机型：取最接近的一行，不往大里估
  assert.deepEqual(size(400, 870, "large"), { w: 336, h: 352 });   // 比最接近的那行窄：按比例缩小
  assert.deepEqual(size(320, 693, "large"), { w: 273, h: 276 });   // “放大显示”的 14 Pro：按比例缩小
  assert.deepEqual(size(1024, 1366, "extraLarge"), { w: 795, h: 379 }); // iPad 单独一张表
  assert.deepEqual(size(1180, 820, "large"), { w: 342, h: 342 });
  assert.deepEqual(size(1032, 1376, "medium"), { w: 379, h: 170 });
  assert.deepEqual({ ...W.widgetSizeFor(null, "large") }, { w: 329, h: 345 });
});

// ---- 整个脚本在 Scriptable 替身里跑一遍 ----

const URL_OK = "https://kb.example.com/widget/tok.json";

test("各尺寸 / 模式都能渲染并设置刷新时间与点击链接", async () => {
  for (const family of ["small", "medium", "large", "extraLarge", "accessoryRectangular", "accessoryInline", "accessoryCircular"]) {
    for (const parameter of ["today", "tomorrow", "week"]) {
      const { widget } = await runWidgetScript({ payload: PAYLOAD, family, parameter, url: URL_OK, nowMs: NOW });
      assert.ok(widget, `${family}/${parameter} 没有设置小组件`);
      assert.ok(widget.refreshAfterDate > new Date(NOW), `${family}/${parameter} 刷新时间不对`);
      assert.ok(widget.url.startsWith("https://kb.example.com/#sem=161"), widget.url);
      assert.ok(widget.texts().length > 0, `${family}/${parameter} 没有内容`);
    }
  }
});

test("明天模式不标“下一节”", async () => {
  const { widget } = await runWidgetScript({ payload: PAYLOAD, parameter: "tomorrow", url: URL_OK, nowMs: NOW });
  const t = widget.texts();
  assert.ok(t.includes("明天") && t.includes("宏观经济学") && !t.includes("下一节"));
});

test("今天（中号）：显示正在上和下一节，并带倒计时", async () => {
  const { widget } = await runWidgetScript({ payload: PAYLOAD, family: "medium", url: URL_OK, nowMs: NOW });
  const t = widget.texts();
  assert.ok(t.includes("今天") && t.includes("第 8 周"));
  assert.ok(t.includes("概率论") && t.includes("上课中") && t.includes("下一节"));
  assert.ok(!t.includes("高等数学")); // 已下课的不占位置
  // 正在上：距 12:15 下课的计时；下一节：14:15 开始的相对时间
  assert.ok(t.includes("[timer→2026-10-26T04:15:00.000Z]"), t.join("|"));
  assert.ok(t.includes("[relative→2026-10-26T06:15:00.000Z]"));
  // 点小组件 / 点某节课：打开网站当天的日视图
  assert.equal(widget.url, "https://kb.example.com/#sem=161&w=8&view=day&d=0");
  assert.ok(widget.urls().every((u) => u.startsWith("https://kb.example.com/#sem=161")));
});

test("小号与锁屏也有倒计时", async () => {
  const small = await runWidgetScript({ payload: PAYLOAD, family: "small", url: URL_OK, nowMs: NOW });
  assert.ok(small.widget.texts().includes("还剩 ") && small.widget.texts().includes("[timer→2026-10-26T04:15:00.000Z]"));
  const rect = await runWidgetScript({ payload: PAYLOAD, family: "accessoryRectangular", url: URL_OK, nowMs: NOW });
  assert.ok(rect.widget.texts().includes("[timer→2026-10-26T04:15:00.000Z]"));
  const circ = await runWidgetScript({ payload: PAYLOAD, family: "accessoryCircular", url: URL_OK, nowMs: NOW });
  assert.deepEqual(circ.widget.texts(), ["下课", "12:15"]);
});

test("小号 list 参数切换为预览同款课程卡片列表", async () => {
  const { widget } = await runWidgetScript({ payload: PAYLOAD, family: "small", parameter: "today list", url: URL_OK, nowMs: NOW });
  const t = widget.texts();
  assert.ok(t.includes("概率论") && t.includes("大学英语"));
  assert.ok(t.includes("10:00–12:15 · B202"));
  assert.ok(!t.includes("上课中") && !t.includes("还剩 "));
  assert.ok(!t.includes("微观经济学"));
  assert.ok(t.includes("还有 1 节"));
});

test("小号 list 的停课提示不占课程名额，只有第三节起才计入余量", async () => {
  const morning = L("概率论", "10:00", "12:15");
  const evening = L("形势与政策", "18:30", "20:00", "JC105");
  const cancelled = [L("体育", "15:10", "16:35")];
  const render = async (lessons) => {
    const payload = { ...PAYLOAD, today: { ...PAYLOAD.today, lessons, cancelled } };
    const { widget } = await runWidgetScript({
      payload, family: "small", parameter: "today list", url: URL_OK,
      nowMs: Date.UTC(2026, 9, 26, 0, 59), screen: { width: 320, height: 568 },
    });
    return widget.texts();
  };

  const two = await render([morning, evening]);
  assert.ok(two.includes("概率论") && two.includes("形势与政策"), two.join("|"));
  assert.ok(two.includes("18:30–20:00 · JC105") && two.includes("停课：体育 15:10"));
  assert.ok(!two.some((text) => text.startsWith("还有 ")));

  const three = await render([morning, L("大学英语", "13:30", "14:55"), evening]);
  assert.ok(three.includes("大学英语") && !three.includes("形势与政策"));
  assert.ok(three.includes("停课：体育 15:10") && three.includes("还有 1 节"));
});

test("明天小号也能使用课程卡片列表", async () => {
  const { widget } = await runWidgetScript({ payload: PAYLOAD, family: "small", parameter: "tomorrow list", url: URL_OK, nowMs: NOW });
  assert.ok(widget.texts().includes("明天") && widget.texts().includes("宏观经济学"));
});

test("铺满（大号）：每天一列，卡片写起止时间、课名、教室和教师", async () => {
  assert.equal(W.parseMode("铺满", "large"), "full");
  assert.equal(W.parseMode("full", "small"), "today");
  const { widget } = await runWidgetScript({ payload: PAYLOAD, family: "large", parameter: "full", url: URL_OK, nowMs: NOW });
  const t = widget.texts();
  assert.equal(t[0], "本周");
  // 星期行不带日期（标题栏写了“10/26–11/1”），省下的高度给卡片
  for (const x of ["周一", "08:20", "高等数学", "A101", "教师A", "金融学"]) assert.ok(t.includes(x), `${x}: ${t.join("|")}`);
  assert.ok(!t.includes("10/26"));
  assert.ok(hasTime(t, "08:20", "09:45"), t.join("|"));
  assert.ok(widget.urls().includes("https://kb.example.com/#sem=161&w=8&view=day&d=4"));
  const medium = await runWidgetScript({ payload: PAYLOAD, family: "medium", parameter: "full", url: URL_OK, nowMs: NOW });
  assert.ok(medium.widget.texts().includes("金融学") && !medium.widget.texts().includes("10/26"));
});

test("窄格子里的教室去掉楼名只留编号；放得下或编号没有字母时保持原样", () => {
  assert.equal(W.fitRoom("德业楼Z4-106", 31, 8.5), "Z4-106");
  assert.equal(W.fitRoom("博文楼JA108", 31, 8.5), "JA108");
  assert.equal(W.fitRoom("德业楼Z4-106", 60, 8.5), "德业楼Z4-106");
  assert.equal(W.fitRoom("食工楼203", 10, 8.5), "食工楼203");
  assert.equal(W.fitRoom("", 31, 8.5), "");
});

test("教室拆成楼名 / 编号两行；课名按列宽估行数", () => {
  assert.equal(W.splitRoom("德业楼Z4-106", 31, 8.5), "德业楼\nZ4-106");
  assert.equal(W.splitRoom("德业楼Z4-106", 60, 8.5), null); // 一行放得下
  assert.equal(W.splitRoom("食工楼203", 10, 8.5), null);    // 拆不开
  assert.equal(W.linesNeeded("财务审计", 31, 10), 2);
  assert.equal(W.linesNeeded("创新创业实践：财会", 31, 10), 3);
  assert.equal(W.linesNeeded("体育", 31, 10), 1);
});

test("只有下午、晚上有课的一周（大号）：教室写全编号，行高铺满", async () => {
  const D = (date, weekday, lessons) => day(date, weekday, lessons, 9);
  const week = { week: 9, monday: "2026-11-02", days: [
    D("2026-11-02", 1, [L("中外古典园林史", "18:30", "20:00", "德正楼Z3-117")]),
    D("2026-11-03", 2, [L("创新创业实践：财会", "13:30", "14:55", "德业楼Z4-106"), L("财务审计", "15:10", "16:35", "德业楼Z4-108")]),
    D("2026-11-04", 3, []),
    D("2026-11-05", 4, [L("经济学前沿", "13:30", "14:55", "德经楼Z1-101"), L("信用管理学", "15:10", "16:35", "博文楼JA108")]),
    D("2026-11-06", 5, [L("成本管理会计", "14:15", "15:40", "德济楼Z2S206")]),
    D("2026-11-07", 6, [L("财务审计", "14:15", "15:40", "博文楼JA108")]),
    D("2026-11-08", 7, []),
  ] };
  const { widget } = await runWidgetScript({ payload: { ...PAYLOAD, week }, family: "large", parameter: "week", url: URL_OK, nowMs: NOW });
  const t = widget.texts();
  assert.ok(t.includes("周六") && !t.includes("周日"), t.join("|"));
  // 只有下午、晚上的课，格子够高：教室编号都在，楼名放得下就分两行写全（编号优先，楼名不挤掉课名）
  for (const code of ["Z3-117", "Z4-106", "Z1-101", "JA108", "Z2S206"]) assert.ok(t.some((x) => x.endsWith(code)), `${code}: ${t.join("|")}`);
  const withBuilding = ["德业楼\nZ4-108", "德经楼\nZ1-101", "博文楼\nJA108", "德济楼\nZ2S206"].filter((room) => t.includes(room));
  assert.ok(withBuilding.length >= 3, t.join("|"));
  // 大屏 6 列（列宽约 47pt）：“18:30–20:00”一行放不下，分两行写全，不再有“18:30–20:…”
  const big = (await runWidgetScript({ payload: { ...PAYLOAD, week }, family: "large", parameter: "week", url: URL_OK, nowMs: NOW, screen: { width: 440, height: 956 } })).widget.texts();
  for (const when of ["18:30–\n20:00", "13:30–\n14:55", "15:10–\n16:35"]) assert.ok(big.includes(when), `${when}: ${big.join("|")}`);
  // 周日也有课（7 列）：仍然写全
  const sunday = { ...week, days: week.days.map((d) => (d.weekday === 7 ? { ...d, lessons: [L("形势与政策", "13:30", "14:55", "博远楼JC105")] } : d)) };
  const seven = (await runWidgetScript({ payload: { ...PAYLOAD, week: sunday }, family: "large", parameter: "week", url: URL_OK, nowMs: NOW })).widget.texts();
  // 7 列也是课名写全、教室编号都在
  assert.ok(seven.includes("创新创业实践：财会") && seven.some((x) => x.endsWith("Z4-106")), seven.join("|"));
  assert.ok(seven.includes("形势与政策") && seven.some((x) => x.endsWith("JC105")), seven.join("|"));
});

test("卡片自适应：字号逐档试，课名、教室、起止时间都写全；放不下才缩字或分行", () => {
  const sizes = { time: 9, name: 10, room: 8.5 };
  const lesson = L("创新创业实践：财会视角", "13:30", "14:55", "德业楼Z4-102");
  // 铺满模式里 85 分钟的格子（约 47×64pt）：原先课名只给两行、被系统缩成小字
  const plan = W.chipPlan(lesson, lesson.name, { width: 47, height: 64, padV: 5, sizes });
  assert.ok(plan.nameFull && plan.room === "Z4-102" && plan.time, JSON.stringify(plan));
  const roomy = W.chipPlan(lesson, lesson.name, { width: 47, height: 80, padV: 5, sizes });
  assert.ok(roomy.nameFull && roomy.room && roomy.time.includes("14:55"), JSON.stringify(roomy));
  // 时间轴上没标这节课的开始时间：开始时间排到教室前面
  const bare = W.chipPlan(lesson, lesson.name, { width: 47, height: 30, padV: 5, sizes, needTime: true });
  assert.equal(bare.time.slice(0, 5), "13:30", JSON.stringify(bare));
  // 格子够高：不缩字，教室分两行写全
  const tall = W.chipPlan(lesson, lesson.name, { width: 47, height: 110, padV: 5, sizes });
  assert.equal(tall.scale, 1);
  assert.ok(tall.nameFull && tall.room === "德业楼\nZ4-102", JSON.stringify(tall));
  // 很矮的格子：先保课名和教室，时间让给左边的时间轴
  const short = W.chipPlan(lesson, lesson.name, { width: 47, height: 30, padV: 5, sizes });
  assert.ok(short.room && !short.time, JSON.stringify(short));
  // 起止时间：一行放得下（字号最多小 20%）就写一行，否则分两行
  assert.equal(W.chipPlan(L("体育", "18:30", "20:00"), "体育", { width: 60, height: 90, padV: 4, sizes }).time, "18:30–20:00");
  assert.equal(W.chipPlan(L("体育", "18:30", "20:00"), "体育", { width: 47, height: 90, padV: 4, sizes }).time, "18:30–\n20:00");
});

test("铺满（大号）：截图里那一周每节课的课名、教室、起止时间都在，时间轴不被截断", async () => {
  const D = (date, weekday, lessons) => day(date, weekday, lessons, 9);
  const lessons = [
    [2, L("创新创业实践：财会视角", "13:30", "14:55", "德业楼Z4-102")], [2, L("财务审计", "15:10", "17:25", "德业楼Z4-116")],
    [4, L("经济学前沿", "13:30", "14:55", "德经楼Z1-113")], [4, L("信用管理学", "15:10", "17:25", "博文楼JA205")],
    [5, L("成本管理会计", "14:15", "16:35", "德济楼Z2-113")], [6, L("财务审计", "14:15", "16:35", "博文楼JA212")],
    [1, L("中外古典园林史", "18:30", "20:50", "")],
  ];
  const dates = ["2026-11-02", "2026-11-03", "2026-11-04", "2026-11-05", "2026-11-06", "2026-11-07", "2026-11-08"];
  const week = { week: 9, monday: dates[0], days: dates.map((d, i) => D(d, i + 1, lessons.filter(([w]) => w === i + 1).map(([, l]) => l))) };
  for (const screen of [{ width: 440, height: 956 }, { width: 393, height: 852 }]) {
    for (const parameter of ["full", "week"]) {
      const t = (await runWidgetScript({ payload: { ...PAYLOAD, week }, family: "large", parameter, url: URL_OK, nowMs: NOW, screen })).widget.texts();
      const all = t.join("|");
      for (const [, l] of lessons) {
        assert.ok(t.includes(l.name), `${parameter} ${screen.width} ${l.name}: ${all}`);
        assert.ok(t.some((x) => x.startsWith(l.start) && x.includes(l.end)), `${parameter} ${screen.width} ${l.start}–${l.end}: ${all}`);
        if (l.room) assert.ok(t.some((x) => x.includes(l.room.replace(/^[^A-Za-z]+/, ""))), `${parameter} ${screen.width} ${l.room}: ${all}`);
      }
    }
  }
});

test("按内容排：每张卡片至少有写全它要的高度，同一节在各天还是对齐的", () => {
  const cols = [
    { lessons: [L("食品营养学（双语）", "08:20", "09:45", "德业楼Z4-106"), L("储藏物害虫与防治", "10:00", "12:15", "食工楼203")], cancelled: [] },
    { lessons: [L("粮油加工工艺与设备", "10:00", "12:15", "德经楼Z1-101"), L("食品物性学", "15:10", "16:35", "德业楼Z4-117")], cancelled: [] },
    { lessons: [L("机械设计基础", "14:15", "16:35", "德业楼Z4-108")], cancelled: [] },
  ];
  const opts = { width: 60, padV: 3, sizes: { time: 9, name: 10, room: 8.5 }, teacher: true };
  const need = (it, fs, lv) => 1.5 + W.chipNeed(it.item, it.item.name, opts, fs, lv);
  for (const scale of ["unit", "time"]) {
    const g = W.gridLayout(cols, 300, { scale, need });
    assert.equal(g.level, 0, scale);
    for (const it of g.cols.flat()) {
      assert.ok(it.height + 1e-6 >= need(it, g.fontScale, 0), `${scale} ${it.item.name} ${it.height}`);
      // 按这个高度排卡片：起止时间、课名、教室都写全
      const plan = W.chipPlan(it.item, it.item.name, { ...opts, height: it.height - 1.5 });
      assert.ok(plan.level <= 1 && plan.nameFull && plan.time.includes("–"), `${scale} ${JSON.stringify(plan)}`);
    }
    assert.ok(Math.max(...g.cols.flat().map((it) => it.top + it.height)) <= 300 + 1e-6);
    // 10:00 开始的两节在周一、周二顶边对齐；时间轴每个开始时间都标上了
    assert.ok(Math.abs(g.cols[0][1].top - g.cols[1][0].top) < 1e-6);
    assert.ok(g.cols.flat().every((it) => it.labeled));
  }
  // 高度不够就逐级少写；连只写课名都摆不下（中号）才退回按比例，卡片自己尽量写
  assert.ok(W.gridLayout(cols, 120, { scale: "unit", need }).level > 0);
  assert.equal(W.gridLayout(cols, 30, { scale: "unit", need }).level, null);
});

test("卡片先比写得全不全：字小一档能写全就不选字大但缺楼名的；窄列里只写“–下课时间”", () => {
  const sizes = { time: 9, name: 10, room: 8.5 };
  const lesson = L("微观经济学", "18:30", "20:50", "德经楼Z1-101");
  const need = W.chipNeed(lesson, lesson.name, { width: 52, padV: 3, sizes }, 0.8, 0);
  const plan = W.chipPlan(lesson, lesson.name, { width: 52, padV: 3, sizes, height: need });
  assert.equal(plan.level, 0, JSON.stringify(plan));
  // 窄列、格子矮：开始时间在时间轴上，卡片写“–09:45”
  const narrow = L("高等数学", "08:20", "09:45", "德业楼Z4-106");
  const p = W.chipPlan(narrow, narrow.name, { width: 40, padV: 3, sizes, height: 34 });
  assert.equal(p.time, "–09:45", JSON.stringify(p));
  // 轴上没标开始时间时不能这么省
  const q = W.chipPlan(narrow, narrow.name, { width: 40, padV: 3, sizes, height: 34, needTime: true });
  assert.ok(q.time.startsWith("08:20"), JSON.stringify(q));
});

test("各机型、两种模式：每节课的开始时间都写得准（在时间轴上它那一格旁边，或者在卡片上）", () => {
  const cols = [
    { lessons: [L("高等数学", "08:20", "09:45"), L("概率论", "10:00", "12:15"), L("大学英语", "14:15", "16:35"), L("微观经济学", "18:30", "20:50")], cancelled: [] },
    { lessons: [L("线性代数", "09:05", "12:15"), L("统计学", "15:10", "16:35"), L("会计学", "18:30", "20:50")], cancelled: [] },
    { lessons: [L("税法", "10:00", "11:25"), L("经济法", "13:30", "14:55"), L("体育", "18:30", "20:00")], cancelled: [] },
    { lessons: [L("管理学", "13:30", "16:35")], cancelled: [] },
    { lessons: [L("选修", "08:20", "09:45"), L("金融学", "14:15", "16:35")], cancelled: [] },
  ];
  const sizes = { time: 9, name: 10, room: 8.5 };
  for (const height of [60, 90, 140, 200, 270, 300]) {
    for (const scale of ["unit", "time"]) {
      const g = W.gridLayout(cols, height, { scale });
      assert.equal(g.scale, scale);
      for (const it of g.cols.flat()) {
        if (it.labeled) {
          const label = g.labels.find((l) => l.text === it.item.start);
          assert.ok(label && Math.abs(label.top - it.top) < 0.5, `${scale} ${height} ${it.item.start}`);
        } else {
          // 轴上没标：卡片上必须写开始时间（格子太矮写不下时至少字号不低于基准的 70%）
          const plan = W.chipPlan(it.item, it.item.name, { width: 46, height: it.height - 1.5, padV: 3, sizes, needTime: true });
          assert.ok(plan.time.startsWith(it.item.start) || it.height < 24, `${scale} ${height} ${it.item.start} h${it.height}`);
        }
      }
      // 所有课都画出来了（不撞课就一节不藏）
      assert.equal(g.cols.flat().length, cols.flatMap((c) => c.lessons).length);
    }
  }
});

test("上午到晚上排满的一周：两节小课在本周和铺满模式里都写教室", async () => {
  const busy = { ...PAYLOAD, week: { ...PAYLOAD.week, days: [
    day("2026-10-26", 1, [L("高等数学", "08:20", "09:45", "A101"), L("概率论", "10:00", "12:15"), L("大学英语", "14:15", "16:35"), L("微观经济学", "18:30", "20:50")]),
    day("2026-10-27", 2, [L("宏观经济学", "10:00", "12:15"), L("统计学", "15:10", "16:35", "C303"), L("会计学", "18:30", "20:50")]),
    day("2026-10-28", 3, [L("线性代数", "09:05", "12:15"), L("金融学", "14:15", "16:35")]),
    day("2026-10-29", 4, [L("管理学", "13:30", "16:35")]),
    day("2026-10-30", 5, [L("税法", "10:00", "11:25", "D404"), L("经济法", "13:30", "14:55"), L("体育", "18:30", "20:00")]),
    day("2026-10-31", 6, [L("选修", "08:20", "09:45", "E505")]), day("2026-11-01", 7, []),
  ] } };
  for (const parameter of ["week", "full"]) {
    const t = (await runWidgetScript({ payload: busy, family: "large", parameter, url: URL_OK, nowMs: NOW })).widget.texts();
    assert.ok(!t.includes("周日"), `${parameter}: ${t.join("|")}`);
    for (const room of ["A101", "C303", "D404", "E505"]) assert.ok(t.includes(room), `${parameter} ${room}: ${t.join("|")}`);
  }
});

test("本周（大号）：每天一列，课程名和教室都在", async () => {
  const { widget } = await runWidgetScript({ payload: PAYLOAD, family: "large", parameter: "week", url: URL_OK, nowMs: NOW });
  const t = widget.texts();
  // 左边是时间轴：每行一个上课时间
  assert.ok(t.includes("08:20") && t.includes("10:00") && t.includes("13:30"), t.join("|"));
  // 每张卡片顶上写自己的起止时间
  assert.ok(hasTime(t, "08:20", "09:45") && hasTime(t, "13:30", "14:55"), t.join("|"));
  // 有周末课时格子太窄：只写开始时间；只有周六有课时不画空的周日
  const withWeekend = (...weekdays) => ({ ...PAYLOAD, week: { ...PAYLOAD.week, days: PAYLOAD.week.days.map((d) => (weekdays.includes(d.weekday) ? { ...d, lessons: [L("选修", "08:20", "09:45")] } : d)) } });
  const six = (await runWidgetScript({ payload: withWeekend(6), family: "large", parameter: "week", url: URL_OK, nowMs: NOW })).widget.texts();
  assert.ok(six.includes("周六") && !six.includes("周日") && !six.includes("08:20–09:45"), six.join("|"));
  const seven = (await runWidgetScript({ payload: withWeekend(7), family: "large", parameter: "week", url: URL_OK, nowMs: NOW })).widget.texts();
  assert.ok(seven.includes("周六") && seven.includes("周日") && seven.includes("13:30"), seven.join("|"));
  // 两节小课（85 分钟）的格子也写教室
  assert.ok(t.includes("A101"), t.join("|"));
  for (const label of ["周一", "周二", "周三", "周四", "周五"]) assert.ok(t.includes(label), label);
  assert.ok(!t.includes("周六"));
  assert.ok(t.includes("金融学") && t.includes("宏观经济学"));
});

test("本周 / 铺满：上过的课整张灰掉（含调过的），没上的还是课程色", async () => {
  const chips = (widget) => {
    const out = [];
    const walk = (n) => {
      if (n.kind === "stack" && n.vertical && n.cornerRadius === 6 && n.backgroundColor) out.push(n);
      for (const c of n.children || []) walk(c);
    };
    walk(widget);
    return out;
  };
  const chipOf = (list, name) => list.find((c) => c.texts().some((t) => t.startsWith(name)));
  const textNodes = (chip) => chip.children.filter((c) => c.kind === "text");
  const days = PAYLOAD.week.days.map((d) => (d.weekday === 1
    ? { ...d, lessons: [{ ...L("高等数学", "08:20", "09:45"), changed: true }, L("概率论", "10:00", "12:15")] }
    : d));
  const payload = { ...PAYLOAD, week: { ...PAYLOAD.week, days } };
  for (const parameter of ["week", "full"]) {
    const { widget } = await runWidgetScript({ payload, family: "large", parameter, url: URL_OK, nowMs: NOW });
    const list = chips(widget);
    const past = chipOf(list, "高等数学");
    const live = chipOf(list, "概率论");
    const later = chipOf(list, "宏观经济学");
    // 灰底（随深浅色变化），不是课程色
    assert.equal(past.backgroundColor.hex, undefined, parameter);
    assert.equal(past.backgroundColor.light.hex, "#e6e8ee", parameter);
    assert.equal(past.backgroundColor.dark.hex, "#2a2d34", parameter);
    assert.equal(later.backgroundColor.hex, "#4b63e0", parameter);
    // 上过的课所有字同一个灰色；调过的也不再标橙色，也没有边框
    const pastTexts = textNodes(past);
    assert.ok(pastTexts.length >= 2, parameter);
    for (const t of pastTexts) assert.equal(t.textColor.light.hex, "#5b6372", `${parameter}: ${t.text}`);
    assert.ok(!past.borderWidth, parameter);
    // 上课中、没上的不受影响
    assert.equal(live.backgroundColor.hex, "#4b63e0", parameter);
    assert.equal(live.borderWidth, 1.5, parameter);
    assert.equal(textNodes(later).find((t) => t.text === "宏观经济学").textColor.light.hex, "#1a1d24", parameter);
  }
});

test("锁屏：显示下一节 / 正在上的课", async () => {
  const { widget } = await runWidgetScript({ payload: PAYLOAD, family: "accessoryInline", url: URL_OK, nowMs: NOW });
  assert.deepEqual(widget.texts(), ["10:00 概率论 @B202"]);
});

test("需要重新登录时在标题栏提示", async () => {
  const { widget } = await runWidgetScript({ payload: { ...PAYLOAD, status: "needs_rebind" }, url: URL_OK, nowMs: NOW });
  assert.ok(widget.texts().includes("需重新登录"));
});

test("离线时用缓存并标注；链接失效 / 没填链接时给出说明", async () => {
  const cache = new Map();
  await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache });
  const offline = await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache, fail: true });
  assert.ok(offline.widget.texts().includes("离线") && offline.widget.texts().includes("概率论"));
  const none = await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, fail: true });
  assert.ok(none.widget.texts().some((x) => x.includes("连不上")));
  const gone = await runWidgetScript({ payload: { detail: "Not Found" }, status: 404, url: URL_OK, nowMs: NOW });
  assert.ok(gone.widget.texts().some((x) => x.includes("已失效")));
  const blank = await runWidgetScript({ payload: PAYLOAD, nowMs: NOW }); // 没经过网站替换链接
  assert.ok(blank.widget.texts().some((x) => x.includes("复制脚本")));
});


test("学期阶段：开学前倒计时、结课后提示", () => {
  const before = W.shanghaiNow(Date.UTC(2026, 8, 1, 2, 0)); // 9-1
  const empty = { ...PAYLOAD, today: day("2026-09-01", 2, [], null), tomorrow: day("2026-09-02", 3, [], null), upcoming: null };
  assert.deepEqual({ ...W.termState(PAYLOAD, before) }, { phase: "before", days: 6, first: "2026-09-07" });
  assert.equal(W.buildPlan(empty, "today", before).empty, "距开学还有 6 天");
  const after = W.shanghaiNow(Date.UTC(2027, 0, 20, 2, 0));
  const done = { ...PAYLOAD, today: day("2027-01-20", 3, [], 20), tomorrow: day("2027-01-21", 4, [], 20), upcoming: null };
  assert.equal(W.buildPlan(done, "today", after).empty, "本学期课程已结束");
  assert.equal(W.buildPlan(done, "tomorrow", after).empty, "本学期课程已结束");
});

test("周末的 week 模式改看下周；工作日看本周", () => {
  const sat = W.shanghaiNow(Date.UTC(2026, 9, 31, 2, 0));
  assert.equal(W.weekToShow(PAYLOAD, sat).title, "下周");
  assert.equal(W.weekToShow(PAYLOAD, W.shanghaiNow(NOW)).title, "本周");
  // 下周也没课：仍然显示本周
  const quiet = { ...PAYLOAD, next_week: { ...PAYLOAD.next_week, days: PAYLOAD.next_week.days.map((d) => ({ ...d, lessons: [] })) } };
  assert.equal(W.weekToShow(quiet, sat).title, "本周");
});

test("标题栏提示的优先级：登录失效 > 数据过旧 > 离线 > 更新中 > 可更新 > 周次", () => {
  const d = PAYLOAD.today;
  assert.equal(W.headerNote({ ...PAYLOAD, status: "captcha" }, true, d, "medium").text, "需重新登录");
  assert.equal(W.headerNote({ ...PAYLOAD, status: "needs_rebind" }, true, d, "medium").text, "需重新登录");
  // 暂时失败服务器会自己重试，不叫用户重新登录；数据太旧时先说数据旧
  assert.equal(W.headerNote({ ...PAYLOAD, status: "error", updated_at: Date.now() / 1000 }, false, d, "medium").text, "刷新失败");
  assert.equal(W.headerNote({ ...PAYLOAD, status: "error", updated_at: Date.now() / 1000 - 3 * 86400 }, false, d, "medium").text, "3 天未更新");
  const old = { ...PAYLOAD, updated_at: Date.now() / 1000 - 3 * 86400 };
  assert.equal(W.headerNote(old, true, d, "medium").text, "3 天未更新");
  const fresh = { ...PAYLOAD, updated_at: Date.now() / 1000 };
  assert.equal(W.headerNote(fresh, true, d, "medium").text, "离线");
  assert.equal(W.headerNote({ ...fresh, refresh: { pending: true } }, true, d, "medium").text, "离线");
  assert.equal(W.headerNote({ ...fresh, refresh: { pending: true } }, false, d, "medium").text, "更新中");
  assert.equal(W.headerNote({ ...fresh, script_version: "sha-000000000002" }, false, d, "medium").text, "脚本可更新");
  assert.equal(W.headerNote(fresh, false, d, "medium").text, "第 8 周");
  assert.equal(W.headerNote(fresh, false, d, "small"), null);
});

test("参数里的提醒分钟：默认 10，0 关闭，过大则封顶", () => {
  const param = (raw, family) => ({ ...W.parseParam(raw, family) });
  assert.deepEqual(param("", "medium"), { mode: "today", remindMinutes: null, smallList: false });
  assert.deepEqual(param("today 15", "medium"), { mode: "today", remindMinutes: 15, smallList: false });
  assert.deepEqual(param("明天", "large"), { mode: "tomorrow", remindMinutes: null, smallList: false });
  assert.deepEqual(param("week 0", "small"), { mode: "today", remindMinutes: 0, smallList: false });
  assert.deepEqual(param("week 999", "large"), { mode: "week", remindMinutes: 180, smallList: false });
  assert.deepEqual(param("full 20", "large"), { mode: "full", remindMinutes: 20, smallList: false });
  assert.deepEqual(param("铺满，5", "large"), { mode: "full", remindMinutes: 5, smallList: false });
  assert.deepEqual(param("today list 15", "small"), { mode: "today", remindMinutes: 15, smallList: true });
  assert.deepEqual(param("明天 列表", "small"), { mode: "tomorrow", remindMinutes: null, smallList: true });
  // 没写数字：用本机记下的，再没有就默认 10；写了数字以 Parameter 为准
  assert.equal(W.remindLead(null, null), 10);
  assert.equal(W.remindLead(null, { want: 25 }), 25);
  assert.equal(W.remindLead(null, { want: 0 }), 0);
  assert.equal(W.remindLead(15, { want: 25 }), 15);
  assert.equal(W.remindLead(0, { want: 25 }), 0);
  assert.equal(W.remindLead(null, { want: "x" }), 10); // 状态文件坏了
});

test("调课：改过的课标“调”并附原安排，停掉的课单独列出", () => {
  const now = W.shanghaiNow(NOW);
  const payload = {
    ...PAYLOAD,
    changed_at: NOW / 1000 - 600,
    today: {
      ...PAYLOAD.today,
      lessons: PAYLOAD.today.lessons.map((l) => (l.name === "大学英语" ? { ...l, room: "B305", changed: true, was: "原 A101" } : l)),
      cancelled: [{ name: "高等数学", start: "08:20", end: "09:45", room: "A101", color: "#4b63e0" },
        { name: "体育", start: "16:45", end: "18:20", room: "", color: "#0f8b8d" }],
    },
  };
  const plan = W.buildPlan(payload, "today", now);
  assert.deepEqual(plan.cancelled.map((c) => c.name), ["体育"]); // 早上那节已经过去，不再提
  assert.ok(W.planHasChanges(plan));
  assert.ok(!W.planHasChanges(W.buildPlan(PAYLOAD, "today", now)));
  assert.equal(W.headerNote(payload, false, payload.today, "medium", { changed: true, nowMs: NOW }).text, "有调课");
  // 一天之前的调课、且画面上没有标记：不再提示
  const old = { ...PAYLOAD, changed_at: NOW / 1000 - 2 * 86400 };
  assert.equal(W.headerNote(old, false, PAYLOAD.today, "medium", { nowMs: NOW }).text, "第 8 周");
  // 提醒里写明已调课
  const english = W.reminderPlan(payload, now, 10, "").find((x) => x.title === "大学英语");
  assert.equal(english.subtitle, "10 分钟后上课 · 已调课");
  assert.equal(english.body, "14:15–16:35 · B305 · （原 A101）");
});

test("课表在排提醒之后变过：提示到 Scriptable 里重排", () => {
  const payload = { ...PAYLOAD, changed_at: 2000 };
  assert.equal(W.needsReminderResync(payload, { remindSyncedAt: 1000, lead: 10 }, 10), true);
  assert.equal(W.needsReminderResync(payload, { remindSyncedAt: 3000, lead: 10 }, 10), false);
  assert.equal(W.needsReminderResync(payload, null, 10), false); // 从没排过提醒
  assert.equal(W.needsReminderResync(payload, { remindSyncedAt: null, lead: 0 }, 0), false); // 关了提醒
  // 改了提前分钟数（包括关掉）：排好的提醒是按旧数字排的
  assert.equal(W.needsReminderResync(payload, { remindSyncedAt: 3000, lead: 10 }, 15), true);
  assert.equal(W.needsReminderResync(payload, { remindSyncedAt: 3000, lead: 10 }, 0), true);
  assert.equal(W.needsReminderResync(payload, { remindSyncedAt: null, lead: 0 }, 10), true);
  assert.equal(W.headerNote(payload, false, PAYLOAD.today, "medium", { resync: true, changed: true, nowMs: NOW }).text, "点按更新提醒");
});

test("下次重画：服务器出门前确认完课表后（课前 25 分钟）画一次", () => {
  const at1340 = W.shanghaiNow(Date.UTC(2026, 9, 26, 5, 40)); // 13:40，14:15 上课
  assert.equal(W.nextRefreshMs(PAYLOAD, at1340), at1340.ms + 10 * 60000); // 13:50
});

test("上课提醒：未来的课提前通知，已开始和不足 1 分钟的不响", () => {
  const now = W.shanghaiNow(NOW);
  const plan = W.reminderPlan(PAYLOAD, now, 10, "https://s/");
  const titles = plan.map((item) => item.title);
  assert.ok(titles.includes("大学英语") && titles.includes("宏观经济学") && titles.includes("金融学"));
  assert.ok(titles.includes("高等数学")); // 下周一，不是今天已经上完的那节
  assert.ok(!titles.includes("概率论"));
  const english = plan.find((item) => item.title === "大学英语");
  assert.equal(english.subtitle, "10 分钟后上课");
  assert.equal(english.body, "14:15–16:35 · A101");
  assert.equal(english.when, W.lessonDate("2026-10-26", "14:05").getTime());
  assert.equal(english.url, "https://s/#sem=161&w=8&view=day&d=0");
  assert.equal(W.reminderPlan(PAYLOAD, now, 0, "https://s/").length, 0);

  const almost = {
    ...PAYLOAD,
    today: day("2026-10-26", 1, [L("形势与政策", "10:34", "11:20")]),
    tomorrow: day("2026-10-27", 2, []),
    week: { days: [] },
    next_week: { days: [] },
    upcoming: null,
  };
  const near = W.reminderPlan(almost, now, 10, "https://s/");
  assert.equal(near.length, 1);
  assert.equal(near[0].subtitle, "4 分钟后上课");
  const tooLate = {
    ...almost,
    today: day("2026-10-26", 1, [L("形势与政策", "10:30", "11:20")]),
  };
  assert.equal(W.reminderPlan(tooLate, now, 10, "https://s/").length, 0);
});

test("工具函数：版本比较、缓存文件名、网站深链接", () => {
  assert.equal(W.SCRIPT_VERSION, "sha-000000000001");
  assert.ok(W.isOutdated("sha-000000000002", W.SCRIPT_VERSION) && !W.isOutdated(W.SCRIPT_VERSION, W.SCRIPT_VERSION));
  assert.ok(!W.isOutdated(null, W.SCRIPT_VERSION) && !W.isOutdated("", W.SCRIPT_VERSION));
  assert.notEqual(W.cacheName("https://a/widget/1.json"), W.cacheName("https://a/widget/2.json"));
  assert.match(W.cacheName("x"), /^nufe-kebiao-[0-9a-f]+\.json$/);
  assert.equal(W.siteLink("https://s/", { semester_id: 161 }, { week: 9, weekday: 3 }), "https://s/#sem=161&w=9&view=day&d=2");
  assert.equal(W.siteLink("https://s/", { semester_id: 161 }, { week: 9, weekday: 1 }, "week"), "https://s/#sem=161&w=9&view=week");
  assert.equal(W.lessonDate("2026-10-26", "08:20").toISOString(), "2026-10-26T00:20:00.000Z");
});

test("周末大号 week：显示下周，每天一列可点进当天", async () => {
  const sat = Date.UTC(2026, 9, 31, 2, 0);
  const payload = { ...PAYLOAD, today: day("2026-10-31", 6, []), tomorrow: day("2026-11-01", 7, []) };
  const { widget } = await runWidgetScript({ payload, family: "large", parameter: "week", url: URL_OK, nowMs: sat });
  assert.equal(widget.texts()[0], "下周");
  assert.equal(widget.texts()[1], "  11/2–11/8");
  const circ = await runWidgetScript({ payload: { ...payload, upcoming: PAYLOAD.next_week.days[0] }, family: "accessoryCircular", url: URL_OK, nowMs: sat });
  assert.deepEqual(circ.widget.texts(), ["周一", "08:20"]);
  assert.equal(widget.url, "https://kb.example.com/#sem=161&w=9&view=week");
  assert.ok(widget.urls().includes("https://kb.example.com/#sem=161&w=9&view=day&d=0"));
});

test("多个账号 / 脚本各自缓存，互不覆盖", async () => {
  const cache = new Map();
  await runWidgetScript({ payload: PAYLOAD, url: "https://kb.example.com/widget/a.json", nowMs: NOW, cache });
  await runWidgetScript({ payload: { ...PAYLOAD, semester: "另一个" }, url: "https://kb.example.com/widget/b.json", nowMs: NOW, cache });
  assert.equal(cache.size, 2);
});

test("更新中：标题栏提示，并大约 2 分钟后再画", async () => {
  const { widget, requests } = await runWidgetScript({
    payload: { ...PAYLOAD, refresh: { pending: true } }, url: URL_OK, nowMs: NOW,
  });
  assert.equal(requests.length, 1);
  assert.ok(widget.texts().includes("更新中"));
  assert.equal(widget.refreshAfterDate.getTime(), NOW + 2 * 60000);
});

test("小组件每次只请求一次：快上课的确认交给服务器", async () => {
  const soon = {
    ...PAYLOAD,
    updated_at: NOW / 1000 - 3600,
    refresh: { pending: false, due: true, fresh: false },
    today: day("2026-10-26", 1, [L("大学英语", "11:00", "12:15")]),
  };
  const run = await runWidgetScript({ payload: soon, url: URL_OK, nowMs: NOW });
  assert.deepEqual(run.requests, [URL_OK]);
  assert.ok(run.widget.texts().includes("更新中") && run.widget.texts().includes("大学英语"));
});

test("小组件画出调课和停课；提醒过期时点按回到 Scriptable", async () => {
  const payload = {
    ...PAYLOAD,
    changed_at: NOW / 1000 - 600,
    today: {
      ...PAYLOAD.today,
      lessons: PAYLOAD.today.lessons.map((l) => (l.name === "概率论" ? { ...l, room: "B305", changed: true, was: "原 B202" } : l)),
      cancelled: [{ name: "体育", start: "16:45", end: "18:20", room: "", color: "#0f8b8d" }],
    },
  };
  const cache = new Map();
  const first = await runWidgetScript({ payload, family: "medium", url: URL_OK, nowMs: NOW, cache });
  const t = first.widget.texts();
  assert.ok(t.includes(" 调") && t.includes("10:00–12:15 · B305（原 B202）"), t.join("|"));
  assert.ok(t.includes("停课：体育 16:45") && t.includes("有调课"));
  assert.ok(first.widget.url.startsWith("https://kb.example.com/#"));

  // 之前在 Scriptable 里排过提醒，之后课表又变了：提示重排，点按直接运行脚本
  await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW - 3600000, cache, inApp: true });
  const stale = await runWidgetScript({ payload, family: "medium", url: URL_OK, nowMs: NOW, cache });
  assert.ok(stale.widget.texts().includes("点按更新提醒"));
  assert.equal(stale.widget.url, `scriptable:///run/${encodeURIComponent("南财课表")}`);
  // 重排之后恢复正常
  await runWidgetScript({ payload, url: URL_OK, nowMs: NOW, cache, inApp: true });
  const ok = await runWidgetScript({ payload, family: "medium", url: URL_OK, nowMs: NOW + 60000, cache });
  assert.ok(!ok.widget.texts().includes("点按更新提醒"));

  for (const family of ["small", "large", "accessoryRectangular", "accessoryInline", "accessoryCircular"]) {
    for (const parameter of ["today", "week"]) {
      const { widget } = await runWidgetScript({ payload, family, parameter, url: URL_OK, nowMs: NOW });
      assert.ok(widget.texts().length > 0, `${family}/${parameter}`);
    }
  }
  const small = await runWidgetScript({ payload, family: "small", url: URL_OK, nowMs: NOW });
  assert.ok(small.widget.texts().includes(" · 调课") && small.widget.texts().includes("B305（原 B202）"));
  const inline = await runWidgetScript({ payload, family: "accessoryInline", url: URL_OK, nowMs: NOW });
  assert.deepEqual(inline.widget.texts(), ["10:00 概率论（调） @B305"]);
});

test("服务器返回的不是 JSON（如反向代理错误页）：按离线处理，用缓存", async () => {
  const cache = new Map();
  await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache });
  const run = await runWidgetScript({ payload: "<html>502 Bad Gateway</html>", status: 502, url: URL_OK, nowMs: NOW, cache });
  assert.ok(run.widget.texts().includes("离线") && run.widget.texts().includes("概率论"));
});

test("桌面刷新只画小组件，不排通知", async () => {
  const run = await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW });
  assert.equal(run.notifications.scheduled.length, 0);
  assert.ok(run.widget.texts().includes("概率论"));
});

test("上课提醒会写进系统通知；Parameter 0 关闭并清掉旧的", async () => {
  const first = await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, inApp: true });
  const english = first.notifications.scheduled.find((n) => n.title === "大学英语");
  assert.equal(english.subtitle, "10 分钟后上课");
  assert.equal(english.triggerDate.toISOString(), "2026-10-26T06:05:00.000Z");
  assert.equal(english.openURL, "https://kb.example.com/#sem=161&w=8&view=day&d=0");
  assert.equal(english.sound, "default");
  assert.ok(!first.notifications.scheduled.some((n) => n.title === "概率论"));

  const again = await runWidgetScript({
    payload: PAYLOAD, url: URL_OK, nowMs: NOW, pending: first.notifications.pending, inApp: true,
  });
  assert.equal(again.notifications.scheduled.length, 0);
  assert.equal(again.notifications.removed.length, 0);

  // 真机上在 Scriptable 里运行时拿不到 Parameter：桌面小组件刷新时把 “today 15” 里的 15 记在本机，运行脚本时照它排
  const cache = new Map();
  await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache, inApp: true });
  const widget15 = await runWidgetScript({ payload: PAYLOAD, parameter: "today 15", url: URL_OK, nowMs: NOW, cache });
  assert.equal(widget15.notifications.scheduled.length, 0); // 桌面进程仍然不碰通知
  assert.ok(widget15.widget.texts().includes("点按更新提醒")); // 排好的是 10 分钟的，提示重排
  assert.equal(widget15.widget.url, `scriptable:///run/${encodeURIComponent("南财课表")}`);
  const custom = await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache, inApp: true });
  const earlier = custom.notifications.scheduled.find((n) => n.title === "大学英语");
  assert.equal(earlier.subtitle, "15 分钟后上课");
  assert.equal(earlier.triggerDate.toISOString(), "2026-10-26T06:00:00.000Z");
  assert.match(custom.alerts[0].message, /上课提醒：提前 15 分钟/);
  const synced = await runWidgetScript({ payload: PAYLOAD, parameter: "today 15", url: URL_OK, nowMs: NOW + 60000, cache });
  assert.ok(!synced.widget.texts().includes("点按更新提醒"));
  // week / full 的 Parameter 同样带分钟数
  await runWidgetScript({ payload: PAYLOAD, family: "large", parameter: "week 20", url: URL_OK, nowMs: NOW, cache });
  const week20 = await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache, inApp: true });
  assert.equal(week20.notifications.scheduled.find((n) => n.title === "大学英语").subtitle, "20 分钟后上课");

  // Parameter 写 0：记下来，运行脚本时清掉旧的
  await runWidgetScript({ payload: PAYLOAD, parameter: "today 0", url: URL_OK, nowMs: NOW, cache });
  const off = await runWidgetScript({
    payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache,
    pending: first.notifications.pending, inApp: true, choose: ["预览今天（中号）"],
  });
  assert.equal(off.notifications.scheduled.length, 0);
  assert.equal(off.notifications.pending.length, 0);
  assert.ok(off.notifications.removed.length > 0);
  assert.match(off.alerts[0].message, /上课提醒：已关闭/);
  // Parameter 没写数字：不覆盖记下的设置
  await runWidgetScript({ payload: PAYLOAD, parameter: "today", url: URL_OK, nowMs: NOW, cache });
  const stillOff = await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache, inApp: true });
  assert.match(stillOff.alerts[0].message, /上课提醒：已关闭/);
});

test("在 Scriptable 里运行 → 提醒时间：选好记到本机并马上重排", async () => {
  const cache = new Map();
  const first = await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache, inApp: true });
  const run = await runWidgetScript({
    payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache, inApp: true,
    pending: first.notifications.pending, choose: ["提醒时间", "提前 30 分钟"],
  });
  assert.ok(run.alerts[1].actions.includes("提前 10 分钟（当前）") && run.alerts[1].actions.includes("关闭提醒"));
  assert.match(run.alerts[2].message, /上课提醒：提前 30 分钟/);
  assert.equal(run.notifications.pending.find((n) => n.title === "大学英语").subtitle, "30 分钟后上课");
  // 下次运行还是 30
  const next = await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache, inApp: true });
  assert.match(next.alerts[0].message, /上课提醒：提前 30 分钟/);
  // 关闭
  const off = await runWidgetScript({
    payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache, inApp: true,
    pending: run.notifications.pending, choose: ["提醒时间", "关闭提醒"],
  });
  assert.equal(off.notifications.pending.length, 0);
  assert.match(off.alerts[2].message, /上课提醒：已关闭/);
  // 连不上又没缓存时菜单里没有这一项
  const broken = await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, inApp: true, fail: true });
  assert.ok(!broken.alerts[0].actions.includes("提醒时间"));
});

test("更新脚本后提醒时间不变：缓存被清、重新生成链接都不回到默认 10 分钟", async () => {
  const cache = new Map();
  await runWidgetScript({
    payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache, inApp: true, choose: ["提醒时间", "提前 30 分钟"],
  });
  const remembered = async (url) => (await runWidgetScript({
    payload: PAYLOAD, url, nowMs: NOW, cache, inApp: true, version: "sha-000000000002",
  })).alerts[0].message;
  assert.match(await remembered(URL_OK), /上课提醒：提前 30 分钟/);
  for (const key of [...cache.keys()]) if (key.startsWith("/cache/")) cache.delete(key);
  assert.match(await remembered(URL_OK), /上课提醒：提前 30 分钟/);
  assert.match(await remembered(URL_OK.replace(/[^/]+\.json$/, "rotated.json")), /上课提醒：提前 30 分钟/);
});

test("旧脚本放在缓存目录的提醒时间：更新后接着用，并搬到不会被清的地方", async () => {
  const legacy = `/cache/${W.cacheName(URL_OK).replace(/\.json$/, ".state.json")}`;
  const cases = [[{ want: 25, lead: 10 }, 25], [{ lead: 20 }, 20], [{ lead: 0 }, null]];
  for (const [state, minutes] of cases) {
    const cache = new Map([[legacy, JSON.stringify(state)]]);
    const run = async () => (await runWidgetScript({
      payload: PAYLOAD, url: URL_OK, nowMs: NOW, cache, inApp: true,
    })).alerts[0].message;
    const expected = minutes ? new RegExp(`上课提醒：提前 ${minutes} 分钟`) : /上课提醒：已关闭/;
    assert.match(await run(), expected);
    cache.delete(legacy);
    assert.match(await run(), expected);
  }
});

test("在 Scriptable 里运行：菜单可预览，也能更新脚本", async () => {
  const preview = await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, inApp: true, choose: ["预览本周（大号）"] });
  assert.equal(preview.presented.length, 1);
  assert.equal(preview.presented[0].presented, "large");
  assert.ok(preview.alerts[0].actions.includes("更新脚本") && preview.alerts[0].actions.includes("打开网站"));

  const newer = `// x\nconst WIDGET_URL = "${URL_OK}";\nconst SCRIPT_VERSION = "sha-000000000002";\n`;
  const cache = new Map();
  const up = await runWidgetScript({
    payload: { ...PAYLOAD, script_version: "sha-000000000002" }, url: URL_OK, nowMs: NOW, inApp: true,
    choose: ["更新脚本"], scriptBody: newer, cache,
  });
  assert.match(up.alerts[0].message, /可更新到 sha-000000000002/);
  assert.equal(cache.get("/Documents/南财课表.js"), newer); // 没开 iCloud：写到本地脚本文件
  assert.equal(up.alerts[1].title, "已更新");

  // 下载回来的不是本人的脚本（比如链接被换过）：拒绝覆盖
  const bad = await runWidgetScript({
    payload: PAYLOAD, url: URL_OK, nowMs: NOW, inApp: true, choose: ["更新脚本"],
    scriptBody: "const SCRIPT_VERSION = \"sha-000000000002\"; // other user", cache: new Map(),
  });
  assert.equal(bad.alerts[1].title, "出错了");
});

const FETCH_KEY = "abcdefghijklmnopqrstuvwxyz0123456789-_ABCDE";

test("代抓密钥：有才放进请求头；没有时不发假值，并提示重新复制脚本", async () => {
  const keyed = await runWidgetScript({ payload: PAYLOAD, url: URL_OK, nowMs: NOW, fetchKey: FETCH_KEY });
  assert.equal(keyed.feedHeaders[0]["X-Widget-Key"], FETCH_KEY);

  // 模板里的占位符不是密钥：旧脚本自我更新来的就是这样
  const bare = await runWidgetScript({
    payload: { ...PAYLOAD, fetch_key_required: true }, url: URL_OK, nowMs: NOW, inApp: true, choose: [],
  });
  assert.equal(bare.feedHeaders[0]["X-Widget-Key"], undefined);
  assert.match(bare.alerts[0].message, /重新复制脚本/);
  const pill = await runWidgetScript({ payload: { ...PAYLOAD, fetch_key_required: true }, url: URL_OK, nowMs: NOW });
  assert.ok(pill.widget.texts().includes("请重新复制脚本"));

  // 服务器没要求（用户关了手机代抓）就不打扰
  const off = await runWidgetScript({ payload: { ...PAYLOAD, fetch_key_required: false }, url: URL_OK, nowMs: NOW });
  assert.ok(!off.widget.texts().includes("请重新复制脚本"));
});

test("更新脚本时把手里的代抓密钥带到新版本；没有密钥就原样写入", async () => {
  const newer = `const WIDGET_URL = "${URL_OK}";\nconst FETCH_KEY = "__WIDGET_FETCH_KEY__";\nconst SCRIPT_VERSION = "sha-000000000002";\n`;
  const keyed = new Map();
  await runWidgetScript({
    payload: PAYLOAD, url: URL_OK, nowMs: NOW, inApp: true, choose: ["更新脚本"], scriptBody: newer, cache: keyed,
    fetchKey: FETCH_KEY,
  });
  assert.equal(keyed.get("/Documents/南财课表.js"), newer.replace("__WIDGET_FETCH_KEY__", FETCH_KEY));
  const bare = new Map();
  await runWidgetScript({
    payload: PAYLOAD, url: URL_OK, nowMs: NOW, inApp: true, choose: ["更新脚本"], scriptBody: newer, cache: bare,
  });
  assert.equal(bare.get("/Documents/南财课表.js"), newer);
});

test("在 Scriptable 里可以选择刷新课表", async () => {
  const pushed = await runWidgetScript({
    payload: PAYLOAD, url: URL_OK, nowMs: NOW, inApp: true, choose: ["刷新课表"],
  });
  assert.match(pushed.alerts[0].message, /上课提醒：提前 10 分钟，已安排 \d+ 条/);
  assert.ok(pushed.alerts[0].actions.includes("刷新课表"));
  assert.equal(pushed.alerts[1].title, "已安排刷新");
  assert.ok(pushed.requests.some((u) => u.includes("refresh=1")));

  const fresh = await runWidgetScript({
    payload: { ...PAYLOAD, refresh: { fresh: true, pending: false, due: false } },
    url: URL_OK, nowMs: NOW, inApp: true, choose: ["刷新课表"],
  });
  assert.equal(fresh.alerts[1].title, "刚刚更新过");

  const relogin = await runWidgetScript({
    payload: { ...PAYLOAD, status: "needs_rebind" },
    url: URL_OK, nowMs: NOW, inApp: true, choose: ["刷新课表"],
  });
  assert.equal(relogin.alerts[1].title, "需要重新登录");
});

// ---- 手机代抓 ----

const TASK = {
  id: "task-1",
  headers: { Accept: "application/json, text/plain, */*", "X-Requested-With": "XMLHttpRequest" },
  login_hosts: ["authserver.nufe.edu.cn"],
  steps: [
    { kind: "course", url: "https://jwxt.nufe.edu.cn/student/for-std/course-table", cookie: "SESSION=jw-1" },
    { kind: "print", url: "https://jwxt.nufe.edu.cn/student/for-std/course-table/semester/161/print-data?semesterId=161&hasExperiment=true", cookie: "SESSION=jw-1" },
  ],
};
const URL_FEED = "https://kebiao.example/widget/tok.json";

test("代抓：用手机的网络取课表页和 print-data，交回服务器，画服务器回的新数据", async () => {
  const fresh = { ...PAYLOAD, today: day("2026-10-26", 1, [L("调过的课", "14:15", "16:35", "C303")]) };
  const run = await runWidgetScript({
    payload: { ...PAYLOAD, fetch: TASK, delegate: true, refresh: { pending: true } }, url: URL_FEED, nowMs: NOW,
    jwxt: (u) => (u.includes("print-data")
      ? { body: '{"studentTableVms":[]}', cookies: [{ name: "SESSION", value: "jw-2" }] }
      : { body: "<html>personId = 1</html>" }),
    upload: () => ({ ok: true, widget: fresh }),
  });
  assert.equal(run.school.length, 2);
  assert.ok(run.school.every((r) => r.headers.Cookie === "SESSION=jw-1" && r.headers["X-Requested-With"]));
  assert.equal(run.uploads.length, 1);
  const { body } = run.uploads[0];
  assert.equal(run.uploads[0].method, "POST");
  assert.equal(body.id, "task-1");
  assert.equal(body.course_html, "<html>personId = 1</html>");
  assert.equal(body.print_data, '{"studentTableVms":[]}');
  assert.deepEqual(body.set_cookies, [{ name: "SESSION", value: "jw-2" }]);
  assert.ok(run.requests.includes("https://kebiao.example/widget/tok/upload"));
  assert.ok(run.widget.texts().includes("调过的课"));
  // 任务里有 cookie：绝不写进缓存
  for (const text of run.files.values()) assert.ok(!String(text).includes("jw-1"));
});

test("代抓：被踢回登录页、学校报错、断网都如实上报，照常画原来的数据", async () => {
  const cases = [
    [{ redirect: "https://authserver.nufe.edu.cn/authserver/login?service=x" }, "expired"],
    [{ url: "https://jwxt.nufe.edu.cn/student/login" }, "expired"],
    [{ status: 503 }, "http_503"],
    [{ throws: "timed out" }, "network"],
  ];
  for (const [reply, error] of cases) {
    const run = await runWidgetScript({
      payload: { ...PAYLOAD, fetch: TASK, refresh: { pending: true } }, url: URL_FEED, nowMs: NOW,
      jwxt: () => reply, upload: () => ({ ok: false, status: "fallback" }),
    });
    assert.equal(run.school.length, 1, error);
    assert.deepEqual(run.uploads[0].body, { id: "task-1", error });
    assert.ok(run.widget.texts().includes("概率论"), error);
  }
});

test("代抓：没有任务时不碰学校；工具函数", async () => {
  const run = await runWidgetScript({ payload: PAYLOAD, url: URL_FEED, nowMs: NOW });
  assert.equal(run.school.length, 0);
  assert.equal(run.uploads.length, 0);
  assert.equal(W.uploadUrl("https://k.example/widget/abc.json"), "https://k.example/widget/abc/upload");
  assert.equal(W.uploadUrl("https://k.example/widget/abc.json?refresh=1"), "https://k.example/widget/abc/upload");
  assert.ok(W.isLoginUrl("https://authserver.nufe.edu.cn/authserver/login", ["authserver.nufe.edu.cn"]));
  assert.ok(W.isLoginUrl("https://jwxt.nufe.edu.cn/student/login/", []));
  assert.ok(!W.isLoginUrl("https://jwxt.nufe.edu.cn/student/for-std/course-table", ["authserver.nufe.edu.cn"]));
});

test("代抓：跳转自己跟，每一跳都带上最新的 cookie；跳出教务就停", async () => {
  const run = await runWidgetScript({
    payload: { ...PAYLOAD, fetch: TASK, refresh: { pending: true } }, url: URL_FEED, nowMs: NOW,
    jwxt: (u) => {
      if (u.endsWith("/course-table")) {
        return { status: 302, redirect: "/student/for-std/course-table/semester/161", cookies: [{ name: "SESSION", value: "jw-2", domain: "jwxt.nufe.edu.cn" }] };
      }
      return u.includes("print-data") ? { body: "{}" } : { body: "<html>page</html>" };
    },
    upload: () => ({ ok: true }),
  });
  assert.deepEqual(run.school.map((r) => r.url), [
    "https://jwxt.nufe.edu.cn/student/for-std/course-table",
    "https://jwxt.nufe.edu.cn/student/for-std/course-table/semester/161",
    TASK.steps[1].url,
  ]);
  assert.deepEqual(run.school.map((r) => r.headers.Cookie), ["SESSION=jw-1", "SESSION=jw-2", "SESSION=jw-2"]);
  const { body } = run.uploads[0];
  assert.equal(body.course_html, "<html>page</html>");
  assert.deepEqual(body.final_urls, ["https://jwxt.nufe.edu.cn/student/for-std/course-table/semester/161", TASK.steps[1].url]);

  for (const [redirect, error] of [["https://evil.example/steal", "blocked"], ["http://jwxt.nufe.edu.cn/x", "blocked"]]) {
    const out = await runWidgetScript({
      payload: { ...PAYLOAD, fetch: TASK, refresh: { pending: true } }, url: URL_FEED, nowMs: NOW,
      jwxt: () => ({ redirect }), upload: () => ({ ok: false }),
    });
    assert.equal(out.school.length, 1, redirect);
    assert.deepEqual(out.uploads[0].body, { id: "task-1", error });
  }
  const loop = await runWidgetScript({
    payload: { ...PAYLOAD, fetch: TASK, refresh: { pending: true } }, url: URL_FEED, nowMs: NOW,
    jwxt: (u) => ({ redirect: u.endsWith("/a") ? "/b" : "/a" }), upload: () => ({ ok: false }),
  });
  assert.deepEqual(loop.uploads[0].body, { id: "task-1", error: "redirect" });
  // 服务器下发的任务地址也要过白名单
  const bad = await runWidgetScript({
    payload: { ...PAYLOAD, fetch: { ...TASK, steps: [{ kind: "course", url: "https://evil.example/", cookie: "SESSION=jw-1" }] }, refresh: { pending: true } },
    url: URL_FEED, nowMs: NOW, upload: () => ({ ok: false }),
  });
  assert.equal(bad.school.length, 0);
  assert.deepEqual(bad.uploads[0].body, { id: "task-1", error: "blocked" });
});

test("代抓：学校迟迟不回完，按剩余预算截断，交回 timeout 并照常画图", async () => {
  const run = await runWidgetScript({
    payload: { ...PAYLOAD, fetch: TASK, refresh: { pending: true } }, url: URL_FEED, nowMs: NOW,
    jwxt: () => ({ hang: true }), upload: () => ({ ok: false }), budgetMs: 5,
  });
  assert.deepEqual(run.uploads[0].body, { id: "task-1", error: "timeout" });
  assert.ok(run.widget.texts().includes("概率论"));
});

test("代抓工具：白名单与相对跳转", () => {
  assert.ok(W.jwxtUrl("https://jwxt.nufe.edu.cn/student/for-std/course-table"));
  assert.ok(W.jwxtUrl("https://jwxt.nufe.edu.cn"));
  for (const u of ["http://jwxt.nufe.edu.cn/", "https://jwxt.nufe.edu.cn.evil.example/", "https://jwxt.nufe.edu.cn:8443/",
    "https://user@jwxt.nufe.edu.cn/", "https://authserver.nufe.edu.cn/", "https://jwxt.nufe.edu.cn\\@evil.example/"]) {
    assert.ok(!W.jwxtUrl(u), u);
  }
  const base = "https://jwxt.nufe.edu.cn/student/for-std/course-table?x=1";
  assert.equal(W.resolveLocation(base, "/student/login"), "https://jwxt.nufe.edu.cn/student/login");
  assert.equal(W.resolveLocation(base, "semester/161"), "https://jwxt.nufe.edu.cn/student/for-std/semester/161");
  assert.equal(W.resolveLocation(base, "?y=2"), "https://jwxt.nufe.edu.cn/student/for-std/course-table?y=2");
  assert.equal(W.resolveLocation(base, "//evil.example/a"), "https://evil.example/a");
  assert.equal(W.resolveLocation(base, "https://authserver.nufe.edu.cn/authserver/login"), "https://authserver.nufe.edu.cn/authserver/login");
});

test("代抓：超过时长上限就不再请求下一步", async () => {
  let t = 0;
  const ctxNet = { console, Request: class { async loadString() { t += 30000; this.response = { statusCode: 200, url: this.url }; return ""; } constructor(u) { this.url = u; } } };
  ctxNet.globalThis = ctxNet;
  vm.runInNewContext(SOURCE.replace("__SCRIPT_VERSION__", "sha-000000000001"), ctxNet);
  const out = await ctxNet.__nufeWidget.delegatedFetch(TASK, () => t);
  assert.deepEqual(JSON.parse(JSON.stringify(out)), { id: "task-1", error: "timeout" });
});

test("开了代抓：课前 37 分钟也重画一次，落在出门前的检查窗口里", () => {
  const at1330 = W.shanghaiNow(Date.UTC(2026, 9, 26, 5, 30)); // 13:30，14:15 上课
  assert.equal(W.nextRefreshMs({ ...PAYLOAD, delegate: true }, at1330), at1330.ms + 8 * 60000); // 13:38
  assert.equal(W.nextRefreshMs(PAYLOAD, at1330), at1330.ms + 20 * 60000); // 13:50
});

test("服务器用 poll_after 定下次来问的时间：只在开了代抓时听，不会比 1 分钟更快", () => {
  const at1200 = W.shanghaiNow(Date.UTC(2026, 9, 26, 4, 0)); // 12:00，12:15 下课还远
  const on = { ...PAYLOAD, delegate: true };
  assert.equal(W.nextRefreshMs({ ...on, poll_after: 300 }, at1200), at1200.ms + 5 * 60000);
  assert.equal(W.nextRefreshMs({ ...on, poll_after: 5 }, at1200), at1200.ms + 60000);
  assert.equal(W.nextRefreshMs({ ...PAYLOAD, poll_after: 300 }, at1200), W.nextRefreshMs(PAYLOAD, at1200));
  for (const bad of [null, 0, -60, "x"]) {
    assert.equal(W.nextRefreshMs({ ...on, poll_after: bad }, at1200), W.nextRefreshMs(on, at1200));
  }
});

test("订阅到日历：链接换成 /calendar，ICS 地址换成 webcal://", () => {
  assert.equal(W.calendarUrl("https://k.example/widget/abc.json"), "https://k.example/widget/abc/calendar");
  assert.equal(W.webcalUrl("https://k.example/ics/xyz.ics"), "webcal://k.example/ics/xyz.ics");
});
