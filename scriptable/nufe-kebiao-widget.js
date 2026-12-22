// Variables used by Scriptable.
// These must be at the very top of the file. Do not edit.
// icon-color: deep-blue; icon-glyph: calendar-alt;

/**
 * 南财课表 · iOS 桌面小组件（Scriptable）
 *
 * 用法：
 *   1. App Store 安装免费的 Scriptable，新建脚本，把这整段粘贴进去（网站设置里“复制脚本”已经填好你的链接）。
 *   2. 桌面长按 → 添加小组件 → Scriptable → 选尺寸 → 编辑小组件：Script 选这个脚本。
 *   3. Parameter 填 today（今天，默认）/ tomorrow（明天）/ week（本周，建议用大号或中号）/
 *      full（铺满：本周课表按时长铺满整块，信息更全，建议大号）。
 *      小号要用课程卡片列表时填 today list 或 tomorrow list（list 也可写成“列表”）。
 *      再加一个数字是提前几分钟上课提醒：today 15；today 0 关闭。不写则提前 10 分钟。
 *      提醒是在 Scriptable 里运行脚本时排的（那时拿不到 Parameter），所以小组件刷新时会把这个数字记在本机，
 *      运行脚本时照它排；数字和已经排好的提醒不一样时标题栏提示“点按更新提醒”。
 *      也可以在 Scriptable 里运行脚本 → “提醒时间”直接选（Parameter 里写了数字的话以 Parameter 为准）。
 *      几块小组件请写同一个数字，后刷新的那块说了算。
 *   锁屏小组件同样可用：显示下一节课和倒计时。
 *   在 Scriptable 里直接运行这个脚本：可以预览各种尺寸、刷新课表、更新脚本、打开网站，
 *   以及“订阅到日历”——把课表作为订阅日历加进苹果“日历”App，之后系统自己定时更新。
 *
 * 调课：服务器每节课出门前（上课前半小时）会替你向学校确认一次课表，小组件在那之后重画。
 *   改了教室 / 时间的课标“调”（附原来的安排），当天停掉的课列在“停课”里，标题栏提示“有调课”。
 *   上课提醒是本机通知，只能在 Scriptable 里运行脚本时安排（小组件进程里排通知会被系统掐掉）；
 *   课表变了、或者改了提前分钟数而提醒还是旧的，标题栏会提示“点按更新提醒”，点一下小组件就会在 Scriptable 里重排。
 *
 * 下面的链接本身就是凭证（只读，能看到你的课表）。泄露了就去网站设置里“重新生成”，再重新复制脚本。
 * 代抓密钥能领到你的教务登录状态，不要把整个脚本发给别人。
 */
const WIDGET_URL = "__WIDGET_URL__";
const FETCH_KEY = "__WIDGET_FETCH_KEY__"; // 从网站复制脚本时填入；更新脚本时会带到新版本
const SCRIPT_VERSION = "__SCRIPT_VERSION__"; // 服务器下发时填入脚本内容的哈希，无需手改

const TZ_OFFSET_MINUTES = 8 * 60;      // 北京时间，学校课表按它算
const STALE_SECONDS = 2 * 86400;       // 课表超过这么久没更新就提示
const CHANGE_NOTE_SECONDS = 86400;     // 一天内发现过调课：标题栏提示（看得到调课标记时一直提示）
const DEFAULT_REMIND_MINUTES = 10;
const MAX_REMIND_MINUTES = 180;
const REMIND_HORIZON_DAYS = 7;         // 安排未来这么多天的提醒；更远的等下次运行
const MAX_REMINDERS = 40;              // iOS 待发送通知上限是 64，留出余量
const REMIND_MIN_GAP_MS = 60 * 1000;
const MAX_REDRAW_MS = 30 * 60000;      // 最长 30 分钟重画一次
const PENDING_REFRESH_MS = 2 * 60000;  // 服务器正在拉课表：大约两分钟后再看
const AFTER_CHECK_MINUTES = 25;        // 服务器在上课前 30 分钟确认课表，之后重画一次把结果画上
const DELEGATE_CHECK_MINUTES = 37;     // 手机代抓：在出门前的检查窗口（课前 40–30 分钟）里自己向学校确认一次
const DELEGATE_BUDGET_MS = 20000;      // 代抓总时长上限：小组件进程活不了太久，超时就交回服务器
const DELEGATE_MAX_HOPS = 5;           // 代抓时一步最多跟几次跳转
const WEEKDAY = ["", "一", "二", "三", "四", "五", "六", "日"];
const FULL_GAP = 6;                    // 周视图 / 铺满：午休、傍晚这些没课的时段压成这么高的间隔
const LABEL_H = 13;                    // 周视图 / 铺满：时间轴一个标签占的高度
// 各机型（竖屏，pt）的小组件尺寸：[屏宽, 屏高, 小号边长, 中/大号宽, 大号高]。来自 Apple 的小组件尺寸表；
// 16 Pro Max 按真机截图量的（大号约 377.9×391.7pt，取整往小里留一点），比表里的 364×382 大
const WIDGET_SIZES = [
  [440, 956, 170, 376, 390], [430, 932, 170, 364, 382], [428, 926, 170, 364, 382],
  [414, 896, 169, 360, 379], [414, 736, 159, 348, 357], [402, 874, 158, 338, 354],
  [393, 852, 158, 338, 354], [390, 844, 158, 338, 354], [375, 812, 155, 329, 345],
  [375, 667, 148, 321, 324], [360, 780, 155, 329, 345], [320, 568, 141, 292, 311],
];
// iPad（竖屏）：[屏宽, 屏高, 小号边长, 中/大号宽, 大号高, 超大号宽]
const IPAD_WIDGET_SIZES = [
  [1024, 1366, 170, 379, 379, 795], [834, 1194, 155, 342, 342, 715], [820, 1180, 155, 342, 342, 715],
  [834, 1112, 150, 328, 328, 676], [810, 1080, 146, 320, 320, 676], [768, 1024, 141, 306, 306, 634],
  [744, 1133, 141, 305, 305, 634],
];
const MODE_ALIASES = {
  today: "today", 今天: "today", 今日: "today", "": "today",
  tomorrow: "tomorrow", 明天: "tomorrow", 明日: "tomorrow",
  week: "week", 本周: "week", 周: "week", 全部: "week", all: "week",
  full: "full", 铺满: "full", 满: "full", 课表: "full", grid: "full",
};

// ======================================================================
// 纯逻辑（不依赖 Scriptable，可在 Node 里测试）
// ======================================================================

// ---- 参数与时间 ----

function parseMode(param, family) {
  const raw = String(param || "").trim();
  const mode = MODE_ALIASES[raw.toLowerCase()] || MODE_ALIASES[raw] || "today";
  // 小号和锁屏放不下一周，退回今天
  if ((mode === "week" || mode === "full") && (family === "small" || String(family || "").startsWith("accessory"))) return "today";
  return mode;
}

/**
 * Parameter：`today` / `tomorrow` / `week` / `full`，可选再跟提前分钟数（`today 15`，`0` 关闭提醒）。
 * 小号加 `list` / `列表` 可改用课程卡片列表（`today list` / `tomorrow list`）。
 * 没写数字时 remindMinutes 为 null，由 remindLead 按本机记下的设置补上。
 */
function parseParam(param, family) {
  const parts = String(param || "").trim().split(/[\s,，]+/).filter(Boolean);
  let modeWord = "";
  let remind = null;
  let smallList = false;
  for (const part of parts) {
    if (/^\d{1,3}$/.test(part)) remind = Math.min(MAX_REMIND_MINUTES, Number(part));
    else if (["list", "cards", "列表", "卡片"].includes(part.toLowerCase())) smallList = true;
    else if (!modeWord) modeWord = part;
  }
  return { mode: parseMode(modeWord, family), remindMinutes: remind, smallList };
}

function validLead(n) {
  return Number.isInteger(n) && n >= 0 && n <= MAX_REMIND_MINUTES;
}

/**
 * 实际用的提前分钟数：Parameter 里写的数字 > 本机记下的（小组件刷新时记的 / 菜单里选的）
 * > 上次排提醒用的 > 默认 10。在 Scriptable 里运行脚本时拿不到 Parameter，全靠本机记下的那个数。
 */
function remindLead(remindMinutes, state) {
  if (validLead(remindMinutes)) return remindMinutes;
  if (state && validLead(state.want)) return state.want;
  if (state && validLead(state.lead)) return state.lead;
  return DEFAULT_REMIND_MINUTES;
}

function shanghaiNow(ms = Date.now()) {
  const d = new Date(ms + TZ_OFFSET_MINUTES * 60000);
  return {
    ms,
    date: d.toISOString().slice(0, 10),
    minutes: d.getUTCHours() * 60 + d.getUTCMinutes(),
    weekday: ((d.getUTCDay() + 6) % 7) + 1,
  };
}

function toMinutes(hm) {
  const [h, m] = String(hm || "").split(":").map(Number);
  return Number.isFinite(h) && Number.isFinite(m) ? h * 60 + m : 0;
}

/** "2026-10-26" + "08:20"（北京时间）→ 绝对时刻，给倒计时用。 */
function lessonDate(isoDate, hm) {
  return new Date(`${isoDate}T${hm}:00+08:00`);
}

function shortDate(iso) {
  const [, m, d] = String(iso || "").split("-");
  return m && d ? `${Number(m)}/${Number(d)}` : "";
}

function daysBetween(fromIso, toIso) {
  return Math.round((Date.parse(`${toIso}T00:00:00Z`) - Date.parse(`${fromIso}T00:00:00Z`)) / 86400000);
}

/** 版本号是服务器上脚本内容的哈希（sha-xxxxxxxxxxxx）：只要和服务器的不一样，就是有新脚本。 */
function isOutdated(latest, current) {
  return Boolean(latest) && String(latest) !== String(current);
}

function fnv(text) {
  let h = 2166136261;
  for (const ch of String(text)) {
    h ^= ch.codePointAt(0);
    h = Math.imul(h, 16777619) >>> 0;
  }
  return h.toString(16);
}

/** 每个链接一份离线缓存：同一台手机上不同账号 / 不同脚本的小组件互不覆盖。 */
function cacheName(url) {
  return `nufe-kebiao-${fnv(url)}.json`;
}

/** 网站上对应的视图：今天 / 明天 → 日视图那一天；本周 → 周视图。 */
function siteLink(base, payload, day, view = "day") {
  const params = [];
  if (payload && payload.semester_id) params.push(`sem=${payload.semester_id}`);
  if (day && day.week) params.push(`w=${day.week}`);
  params.push(`view=${view}`);
  if (view === "day" && day && day.weekday) params.push(`d=${day.weekday - 1}`);
  return `${base}#${params.join("&")}`;
}

function refreshUrl(url) {
  return `${url}${String(url).includes("?") ? "&" : "?"}refresh=1`;
}

function calendarUrl(url) {
  return String(url).replace(/\.json(\?.*)?$/, "/calendar");
}

/** webcal:// 交给 iOS 会直接弹“订阅日历”，订阅后由系统日历定时自己去拉，课表变了也会跟着变。 */
function webcalUrl(icsUrl) {
  return String(icsUrl).replace(/^https?:\/\//i, "webcal://");
}

// ---- 要画什么 ----

/** 缓存可能是昨天拿的：跨过午夜后把“明天”当成今天用；更旧的数据不再显示具体课程。 */
function resolveDays(payload, now) {
  let today = payload && payload.today;
  let tomorrow = payload && payload.tomorrow;
  if (today && today.date !== now.date) {
    if (tomorrow && tomorrow.date === now.date) {
      today = tomorrow;
      tomorrow = null;
    } else {
      today = null;
      tomorrow = null;
    }
  }
  return { today, tomorrow };
}

/**
 * 给课程标上状态：past 已下课 / live 正在上 / next 下一节 / later 之后。
 * 只有“今天”才标 next；明天、本周其他天传 markNext=false。
 */
function annotate(lessons, nowMinutes, markNext = true) {
  let nextMarked = !markNext;
  return (lessons || []).map((lesson) => {
    const start = toMinutes(lesson.start);
    const end = toMinutes(lesson.end);
    let state = "later";
    if (end <= nowMinutes) state = "past";
    else if (start <= nowMinutes) state = "live";
    else if (!nextMarked) {
      state = "next";
      nextMarked = true;
    }
    return { ...lesson, state };
  });
}

/** 当天停掉的课；今天的只留还没到下课时间的（已经过去的停课不用再提）。 */
function cancelledOn(day, nowMinutes = -1) {
  return ((day && day.cancelled) || []).filter((c) => toMinutes(c.end) > nowMinutes);
}

/** 学期阶段：before 开学前 / after 课程已结束 / during 学期中（含中间的假期）。 */
function termState(payload, now) {
  const term = payload && payload.term;
  if (!term) return { phase: "during" };
  if (now.date < term.first_day) return { phase: "before", days: daysBetween(now.date, term.first_day), first: term.first_day };
  if (now.date > term.last_day) return { phase: "after" };
  return { phase: "during" };
}

function emptyText(day, payload, now, which) {
  const term = termState(payload, now);
  if (term.phase === "before") return `距开学还有 ${term.days} 天`;
  if (term.phase === "after") return "本学期课程已结束";
  if (!day) return "数据过旧，点开刷新";
  if (!day.week) return "假期中";
  return which === "tomorrow" ? "明天没有课" : "今天没有课";
}

/** 今天之后第一个有课的日子：明天有课就是明天；否则用服务端给的 upcoming（两周内）。 */
function nextClassDay(payload, now, tomorrow) {
  if (tomorrow && tomorrow.lessons && tomorrow.lessons.length) return tomorrow;
  const up = payload && payload.upcoming;
  return up && up.date > now.date && up.lessons && up.lessons.length ? up : null;
}

function dayLabel(day, now) {
  const tomorrowIso = shanghaiNow(now.ms + 24 * 3600000).date;
  if (day.date === tomorrowIso) return `明天 · 周${WEEKDAY[day.weekday]}`;
  return `下次上课 · 周${WEEKDAY[day.weekday]} ${shortDate(day.date)}`;
}

function previewOf(day, now) {
  return { title: dayLabel(day, now), day, lessons: annotate(day.lessons, -1, false), cancelled: cancelledOn(day) };
}

/**
 * 今天 / 明天模式要画的内容：标题、课程列表、停课、空状态文案。
 * 当天课上完 / 周末 / 假期里会顺带预告下次上课，避免看到一块空白。
 */
function buildPlan(payload, mode, now) {
  const { today, tomorrow } = resolveDays(payload, now);
  if (mode === "tomorrow") {
    const day = tomorrow;
    const plan = {
      title: "明天",
      day,
      lessons: day ? annotate(day.lessons, -1, false) : [],
      cancelled: cancelledOn(day),
      empty: emptyText(day, payload, now, "tomorrow"),
    };
    const next = day && !plan.lessons.length ? nextClassDay(payload, now, null) : null;
    if (next) plan.preview = previewOf(next, now);
    return plan;
  }
  if (!today) return { title: "今天", day: null, lessons: [], cancelled: [], empty: "数据过旧，点开刷新" };
  const all = annotate(today.lessons, now.minutes);
  const remaining = all.filter((l) => l.state !== "past");
  const cancelled = cancelledOn(today, now.minutes);
  if (remaining.length) {
    return { title: "今天", day: today, lessons: remaining, total: all.length, cancelled, empty: "" };
  }
  const plan = {
    title: "今天",
    day: today,
    lessons: [],
    cancelled,
    empty: all.length ? "今天的课都上完了" : emptyText(today, payload, now, "today"),
  };
  const next = nextClassDay(payload, now, tomorrow);
  if (next) plan.preview = previewOf(next, now);
  return plan;
}

/** week 模式看哪一周：周末本周剩下的日子都没课时，改看下周。 */
function weekToShow(payload, now) {
  const current = payload && payload.week;
  const next = payload && payload.next_week;
  const days = (current && current.days) || [];
  const restHasClass = days.some((d) => d.date >= now.date && d.lessons && d.lessons.length);
  const nextHasClass = next && next.days && next.days.some((d) => d.lessons && d.lessons.length);
  if (now.weekday >= 6 && !restHasClass && nextHasClass) return { title: "下周", block: next, isNext: true };
  return { title: "本周", block: current || { days: [] }, isNext: false };
}

/** 周一到周五总是画；周末画到最后一个有课的日子：只有周六有课就是 6 列，空着的周日不占位置。 */
function weekColumns(block, now) {
  const days = (block && block.days) || [];
  let count = 5;
  days.forEach((d, i) => {
    if (i >= 5 && ((d.lessons && d.lessons.length) || (d.cancelled && d.cancelled.length))) count = i + 1;
  });
  return days.slice(0, count).map((d) => ({
    ...d,
    isToday: d.date === now.date,
    lessons: annotate(d.lessons, d.date === now.date ? now.minutes : d.date < now.date ? 24 * 60 : -1,
      d.date === now.date),
    cancelled: d.date < now.date ? [] : cancelledOn(d, d.date === now.date ? now.minutes : -1),
  }));
}

function hm(minutes) {
  return `${String(Math.floor(minutes / 60)).padStart(2, "0")}:${String(minutes % 60).padStart(2, "0")}`;
}

/** 课的节次：“3–5” → [3, 5]，“6” → [6, 6]；没写节次时返回 null。 */
function unitRange(item) {
  const m = /^(\d+)(?:\D+(\d+))?$/.exec(String((item && item.units) || "").trim());
  if (!m) return null;
  const a = Number(m[1]);
  const b = m[2] ? Number(m[2]) : a;
  return b >= a ? [a, b] : null;
}

/** 一周里每节课（lessons + cancelled，按列）：{ kind, item, col, s, e, units }，去掉起止时间不对的。 */
function gridItems(columns) {
  return columns.map((col, c) => [
    ...(col.lessons || []).map((item) => ({ kind: "lesson", item })),
    ...(col.cancelled || []).map((item) => ({ kind: "cancelled", item })),
  ].map((it) => ({ ...it, col: c, s: toMinutes(it.item.start), e: toMinutes(it.item.end), units: unitRange(it.item) }))
    .filter((it) => it.e > it.s)
    .sort((a, b) => a.s - b.s || (a.kind === "lesson" ? -1 : 1)));
}

/**
 * 没写节次的课，按同一周里别的课补上：开始时间相同的取它的起始节，结束时间相同的取它的结束节。
 * 有一节补不上就返回 false——这时整张表按真实时间排，免得画错位置。
 */
function fillUnits(all) {
  const first = new Map();
  const last = new Map();
  for (const it of all) {
    if (!it.units) continue;
    first.set(it.s, it.units[0]);
    last.set(it.e, it.units[1]);
  }
  for (const it of all) {
    if (it.units) continue;
    const a = first.get(it.s);
    const b = last.get(it.e);
    if (a === undefined || b === undefined || b < a) return false;
    it.units = [a, b];
  }
  return all.length > 0;
}

/**
 * 把一周的纵轴切成小段：segs[k] 是第 k 和 k+1 条分界线之间的一段，{ ideal } 按比例分高度，{ gap: true } 是固定的 FULL_GAP。
 * 按时间（"time"）：一周里有课的时段合并成几块，块里每个开始 / 下课时刻是一条分界线，一段的 ideal 是它的分钟数；
 * 按节次（"unit"）：用到的每一节是一段，ideal 都是 1；节号不连续或前后两节隔了半小时以上（午休、傍晚）的地方断开。
 * 返回 { segs, startIdx(it), endIdx(it) }：一节课从哪条分界线画到哪条。
 */
function gridSegments(all, mode) {
  const segs = [];
  if (mode === "unit") {
    const used = new Set();
    const startOf = new Map();
    const endOf = new Map();
    for (const it of all) {
      for (let u = it.units[0]; u <= it.units[1]; u += 1) used.add(u);
      startOf.set(it.units[0], Math.min(startOf.get(it.units[0]) ?? Infinity, it.s));
      endOf.set(it.units[1], Math.max(endOf.get(it.units[1]) ?? -Infinity, it.e));
    }
    const units = [...used].sort((a, b) => a - b);
    const top = new Map();
    const bottom = new Map();
    units.forEach((u, i) => {
      if (i > 0 && (u !== units[i - 1] + 1 || (startOf.has(u) && endOf.has(u - 1) && startOf.get(u) - endOf.get(u - 1) >= 30))) {
        segs.push({ gap: true });
      }
      top.set(u, segs.length);
      segs.push({ ideal: 1 });
      bottom.set(u, segs.length);
    });
    return { segs, startIdx: (it) => top.get(it.units[0]), endIdx: (it) => bottom.get(it.units[1]) };
  }
  const spans = all.map((it) => [it.s, it.e]).sort((a, b) => a[0] - b[0]);
  const blocks = [];
  for (const [s, e] of spans) {
    const last = blocks[blocks.length - 1];
    if (last && s <= last[1]) last[1] = Math.max(last[1], e);
    else blocks.push([s, e]);
  }
  const at = new Map();
  blocks.forEach(([bs, be], i) => {
    if (i > 0) segs.push({ gap: true });
    const marks = [...new Set(all.flatMap((it) => [it.s, it.e]).filter((t) => t >= bs && t <= be))].sort((a, b) => a - b);
    marks.forEach((t, j) => {
      if (j > 0) segs.push({ ideal: t - marks[j - 1] });
      at.set(t, segs.length);
    });
  });
  return { segs, startIdx: (it) => at.get(it.s), endIdx: (it) => at.get(it.e) };
}

/**
 * 摆分界线：每一段至少 t × 它按比例该占的高度，每节课至少它要的高度（need，写全它的字），
 * 相邻两个时间轴标签之间至少 LABEL_H。从上往下逐条取下限（最长路径），返回每条分界线的 y。
 */
function placeBounds(segs, cons, labelIdx, height, t) {
  const gaps = segs.filter((s) => s.gap).length * FULL_GAP;
  const ideal = segs.reduce((sum, s) => sum + (s.ideal || 0), 0);
  const unit = ideal ? (height - gaps) / ideal : 0;
  const ending = segs.map(() => []);
  for (const c of cons) ending[c.b - 1].push(c);
  const prevLabel = new Map(labelIdx.map((k, i) => [k, i ? labelIdx[i - 1] : -1]));
  const y = [0];
  segs.forEach((seg, k) => {
    let v = y[k] + (seg.gap ? FULL_GAP : t * unit * seg.ideal);
    for (const c of ending[k]) v = Math.max(v, y[c.a] + c.need);
    const p = prevLabel.get(k + 1);
    if (p !== undefined && p >= 0) v = Math.max(v, y[p] + LABEL_H);
    y.push(v);
  });
  // 最后一个标签下面也要放得下它自己
  if (labelIdx.length) y[segs.length] = Math.max(y[segs.length], y[labelIdx[labelIdx.length - 1]] + LABEL_H);
  return y;
}

/**
 * 在 height 里摆得下就尽量按比例（t 越大越接近纯按比例），摆不下返回 null。
 * 不给 need 时 t = 1，就是纯按比例。
 */
function solveBounds(segs, cons, labelIdx, height) {
  const fits = (t) => placeBounds(segs, cons, labelIdx, height, t)[segs.length] <= height + 1e-6;
  if (fits(1)) return placeBounds(segs, cons, labelIdx, height, 1);
  if (!fits(0)) return null;
  let lo = 0;
  let hi = 1;
  for (let i = 0; i < 24; i += 1) {
    const mid = (lo + hi) / 2;
    if (fits(mid)) lo = mid;
    else hi = mid;
  }
  return placeBounds(segs, cons, labelIdx, height, lo);
}

const DETAIL_LEVELS = 5; // chipPlan 的 level：0 全写（起止、课名、教室带楼名）… 4 只有课名第一行和教室

/**
 * 周视图 / 铺满共用的版面。scale 为 "unit"（周视图，按节次）或 "time"（铺满，按真实时间）；
 * 有课没写节次又补不上时，按节次也退成按时间。
 * 两种都把课画在自己真实的起止位置：不再把开始时间相近的课并成一行，不撞课的课一节都不会被藏起来；
 * 真撞课（时间重叠）画不下第二张，记在前一张上（“+1”）。
 *
 * need(entry, fontScale, level) 给出一张卡片按某档字号写到某个详细程度要多高（pt，写不下返回 Infinity）。
 * 给了 need 就按内容排：格子高度先保证每节课都写得全，剩下的高度再按比例（按节次 / 按时长）分——
 * 两节的小课字多就多给点高度，四节的长课字少就少给点；同一节的分界线在各天还是对齐的，时间轴照样准。
 * 依次试“全写”的 1 / 0.9 / 0.8 倍字号、再逐级少写（先省楼名，再省下课时间……），取第一个摆得下的；
 * 全都摆不下（中号这种很矮的格子）才退回纯按比例，由卡片自己尽量写。
 * 返回 { scale, level, fontScale, labels: [{ top, text, unit }], cols: [[{ kind, item, top, height, more, labeled }]] }，单位 pt；
 * labeled 表示这节课的开始时间正好标在时间轴上它那一格旁边。
 */
function gridLayout(columns, height, { scale = "time", need } = {}) {
  const perCol = gridItems(columns);
  const all = perCol.flat();
  if (!all.length) return { scale, labels: [], cols: columns.map(() => []) };
  const mode = scale === "unit" && fillUnits(all) ? "unit" : "time";
  const { segs, startIdx, endIdx } = gridSegments(all, mode);
  // 每列真正画出来的课（撞课的第二节记在前一张上）
  const drawn = perCol.map((items) => {
    const out = [];
    let busyUntil = -1;
    for (const it of items) {
      if (it.s < busyUntil) {
        if (it.kind === "lesson" && out.length) out[out.length - 1].more += 1;
        continue;
      }
      out.push({ ...it, a: startIdx(it), b: endIdx(it), more: 0 });
      busyUntil = it.e;
    }
    return out;
  });
  const flat = drawn.flat();
  const labelIdx = [...new Set(flat.map((it) => it.a))].sort((a, b) => a - b);
  let bounds = null;
  let level = null;
  let fontScale = null;
  if (need) {
    search: for (let lv = 0; lv < DETAIL_LEVELS; lv += 1) {
      for (const fs of CHIP_SCALES) {
        const cons = flat.map((it) => ({ a: it.a, b: it.b, need: need(it, fs, lv) }));
        if (cons.some((c) => !Number.isFinite(c.need))) continue;
        bounds = solveBounds(segs, cons, labelIdx, height);
        if (bounds) {
          level = lv;
          fontScale = fs;
          break search;
        }
      }
    }
  }
  if (!bounds) bounds = solveBounds(segs, [], [], height);
  // 时间轴：每个开始位置标那里最早的开始时间；挨得太近就省掉后一个（那节课的卡片自己写时间）
  const labels = [];
  for (const k of labelIdx) {
    const first = flat.filter((it) => it.a === k).sort((x, y) => x.s - y.s)[0];
    const top = bounds[k];
    if (labels.length && top < labels[labels.length - 1].top + LABEL_H - 1e-6) continue;
    labels.push({ top, text: hm(first.s), minutes: first.s, unit: mode === "unit" ? first.units[0] : null, idx: k });
  }
  const labeled = new Map(labels.map((l) => [l.idx, l.minutes]));
  const cols = drawn.map((items) => items.map((it) => ({
    kind: it.kind, item: it.item, top: bounds[it.a], height: bounds[it.b] - bounds[it.a], more: it.more,
    labeled: labeled.get(it.a) === it.s,
  })));
  return { scale: mode, level, fontScale, labels, cols };
}

/**
 * 本机的小组件尺寸（pt）：{ w, h }。先按屏幕尺寸查 Apple 的尺寸表（iPhone、iPad 各一张）；
 * 查不到（新机型、“放大显示”）就取最接近的一行，屏幕比它窄时按比例缩小——只缩不放，估大了会溢出。
 */
function widgetSizeFor(screen, family) {
  const w = screen ? Math.min(screen.w, screen.h) : 0;
  const h = screen ? Math.max(screen.w, screen.h) : 0;
  const table = w >= 600 ? IPAD_WIDGET_SIZES : WIDGET_SIZES;
  let row = table.find((r) => r[0] === w && r[1] === h);
  let k = 1;
  if (!row) {
    row = w ? table.reduce((best, r) => (Math.hypot(r[0] - w, r[1] - h) < Math.hypot(best[0] - w, best[1] - h) ? r : best))
      : WIDGET_SIZES.find((r) => r[0] === 375 && r[1] === 812); // 认不出屏幕：按常见的小屏估
    k = w ? Math.min(1, w / row[0], h / row[1]) : 1;
  }
  const [, , small, wide, tall, xl] = row.map((v) => Math.floor(v * k));
  if (family === "small") return { w: small, h: small };
  if (family === "medium") return { w: wide, h: small };
  if (family === "extraLarge") return { w: xl || wide * 2 + 16, h: tall };
  return { w: wide, h: tall };
}

/** 画面上有没有调课 / 停课标记。 */
function showsChanges(lessons, cancelled) {
  return (cancelled && cancelled.length > 0) || (lessons || []).some((l) => l.changed && l.state !== "past");
}

function planHasChanges(plan) {
  return showsChanges(plan.lessons, plan.cancelled) || Boolean(plan.preview && showsChanges(plan.preview.lessons, plan.preview.cancelled));
}

/** 已经排好的本机提醒过期了：要的分钟数和排的时候不一样，或者课表在那之后变过。 */
function needsReminderResync(payload, state, remindMinutes) {
  if (!state || !validLead(state.lead)) return false; // 从没在 Scriptable 里排过提醒
  if (validLead(remindMinutes) && remindMinutes !== state.lead) return true; // 改了提前分钟数，或关掉了
  if (!remindMinutes || !payload || !payload.changed_at) return false;
  if (!state.remindSyncedAt) return false;
  return payload.changed_at > state.remindSyncedAt;
}

/** 自动刷新停了、要用户自己登录一次才会恢复。error 只是暂时失败，服务器会自己重试。 */
function needsLogin(payload) {
  return Boolean(payload) && (payload.status === "needs_rebind" || payload.status === "captcha");
}

/**
 * 标题栏右侧只放一条最要紧的提示：
 * 登录失效 > 数据过旧 > 刷新失败 > 离线 > 更新中 > 提醒要重排 > 有调课 > 脚本可更新 > 要重新复制脚本 > 周次。
 */
function headerNote(payload, offline, day, family, extra = {}) {
  if (needsLogin(payload)) return { text: "需重新登录", tone: "warn" };
  const nowSec = (extra.nowMs || Date.now()) / 1000;
  const age = payload && payload.updated_at ? nowSec - payload.updated_at : 0;
  if (age > STALE_SECONDS) return { text: `${Math.floor(age / 86400)} 天未更新`, tone: "warn" };
  if (payload && payload.status === "error") return { text: "刷新失败", tone: "warn" };
  if (offline) return { text: "离线", tone: "faint" };
  if (payload && payload.refresh && (payload.refresh.pending || payload.refresh.due)) {
    return { text: "更新中", tone: "accent" };
  }
  if (extra.resync) return { text: "点按更新提醒", tone: "warn" };
  const recent = payload && payload.changed_at && nowSec - payload.changed_at < CHANGE_NOTE_SECONDS;
  if (extra.changed || recent) return { text: "有调课", tone: "warn" };
  if (payload && isOutdated(payload.script_version, SCRIPT_VERSION)) return { text: "脚本可更新", tone: "accent" };
  if (payload && needsFetchKey(payload)) return { text: "请重新复制脚本", tone: "accent" };
  if (day && day.week && family !== "small") return { text: `第 ${day.week} 周`, tone: "faint" };
  return null;
}

/**
 * 下次重画：最近的上下课时刻、服务器确认完下一节课之后（课前 25 分钟）、北京时间零点后一分钟、
 * 最多 30 分钟，取最早（至少 1 分钟后）。课表正在向学校拉取时改为大约 2 分钟后再看一眼。
 * 开了手机代抓（payload.delegate）时再加课前 37 分钟：落在检查窗口里，由手机自己去学校确认；
 * 服务器还会用 poll_after（秒）说多久后再来问，到点来取代抓任务，快上课时最多 15 分钟一次。
 */
function nextRefreshMs(payload, now) {
  const candidates = [now.ms + MAX_REDRAW_MS];
  const minutesToMidnight = 24 * 60 - now.minutes;
  candidates.push(now.ms + (minutesToMidnight + 1) * 60000);
  const { today } = resolveDays(payload, now);
  for (const lesson of (today && today.lessons) || []) {
    const start = toMinutes(lesson.start);
    const marks = [start - AFTER_CHECK_MINUTES, start, toMinutes(lesson.end)];
    if (payload.delegate) marks.push(start - DELEGATE_CHECK_MINUTES);
    for (const t of marks) {
      if (t > now.minutes) candidates.push(now.ms + (t - now.minutes) * 60000);
    }
  }
  const exam = examInfo(payload);
  if (exam) {
    const start = Date.parse(exam.start_at);
    if (start > now.ms) candidates.push(start);
  }
  const refresh = payload && payload.refresh;
  if (refresh && (refresh.pending || refresh.due)) candidates.push(now.ms + PENDING_REFRESH_MS);
  const pollAfter = payload && payload.delegate ? Number(payload.poll_after) : 0;
  if (pollAfter > 0) candidates.push(now.ms + pollAfter * 1000);
  return Math.max(now.ms + 60000, Math.min(...candidates));
}

// ---- 上课提醒（本机通知） ----

/** 未来几天有课的日子（去重）。今天 / 明天会按缓存日期纠正，避免把昨天的“今天”排进提醒。 */
function lessonDays(payload, now) {
  const seen = new Set();
  const out = [];
  const add = (day) => {
    if (!day || !day.date || seen.has(day.date)) return;
    const delta = daysBetween(now.date, day.date);
    if (!Number.isFinite(delta) || delta < 0 || delta > REMIND_HORIZON_DAYS) return;
    if (!day.lessons || !day.lessons.length) return;
    seen.add(day.date);
    out.push(day);
  };
  const { today, tomorrow } = resolveDays(payload, now);
  add(today);
  add(tomorrow);
  add(payload && payload.upcoming);
  for (const block of [payload && payload.week, payload && payload.next_week]) {
    for (const day of (block && block.days) || []) add(day);
  }
  out.sort((a, b) => (a.date < b.date ? -1 : 1));
  return out;
}

/** 提醒 ID 带上教室和下课时间：调了课，旧提醒的 ID 对不上，会被删掉重排。 */
function reminderId(date, lesson) {
  return `nufe-kb-${date}-${lesson.start}-${fnv(`${lesson.end}|${lesson.name}|${lesson.room || ""}`)}`;
}

/** 本地通知计划：每节未来的课一条，提前 leadMinutes 分钟。已经开始、或不足 1 分钟的不再响。 */
function reminderPlan(payload, now, leadMinutes, base) {
  const lead = Number(leadMinutes);
  if (!Number.isFinite(lead) || lead <= 0) return [];
  const items = [];
  const seen = new Set();
  for (const day of lessonDays(payload, now)) {
    for (const lesson of day.lessons) {
      const startMs = lessonDate(day.date, lesson.start).getTime();
      if (startMs - now.ms < REMIND_MIN_GAP_MS) continue;
      const when = Math.max(now.ms + 5000, startMs - lead * 60000);
      if (when >= startMs) continue;
      const id = reminderId(day.date, lesson);
      if (seen.has(id)) continue;
      seen.add(id);
      const mins = Math.max(1, Math.round((startMs - when) / 60000));
      const soon = mins <= 1 ? "即将上课" : `${mins} 分钟后上课`;
      items.push({
        id,
        title: lesson.name,
        subtitle: lesson.changed ? `${soon} · 已调课` : soon,
        body: [`${lesson.start}–${lesson.end}`, lesson.room, lesson.was ? `（${lesson.was}）` : ""].filter(Boolean).join(" · "),
        when,
        url: base ? siteLink(base, payload, day) : "",
      });
    }
  }
  const exam = payload && payload.next_exam;
  if (exam && exam.start_at) {
    const startMs = Date.parse(exam.start_at);
    const days = daysBetween(now.date, String(exam.start_at).slice(0, 10));
    if (Number.isFinite(startMs) && days >= 0 && days <= REMIND_HORIZON_DAYS && startMs - now.ms >= REMIND_MIN_GAP_MS) {
      const when = Math.max(now.ms + 5000, startMs - lead * 60000);
      if (when < startMs) {
        const mins = Math.max(1, Math.round((startMs - when) / 60000));
        items.push({
          id: `nufe-kb-exam-${fnv(`${exam.start_at}|${exam.course}|${exam.room || ""}`)}`,
          title: `[考试] ${exam.course || "未命名考试"}`,
          subtitle: mins <= 1 ? "即将考试" : `${mins} 分钟后考试`,
          body: [exam.time, exam.room, exam.seat_no != null ? `座位 ${exam.seat_no}` : ""].filter(Boolean).join(" · "),
          when,
          url: base || "",
        });
      }
    }
  }
  items.sort((a, b) => a.when - b.when);
  return items.slice(0, MAX_REMINDERS);
}

function triggerMs(value) {
  const ms = new Date(value).getTime();
  return Number.isFinite(ms) ? ms : NaN;
}

function reminderUnchanged(existing, item) {
  if (!existing || existing.identifier !== item.id) return false;
  if (existing.title !== item.title || existing.subtitle !== item.subtitle || existing.body !== item.body) return false;
  const ms = triggerMs(existing.triggerDate || existing.nextTriggerDate);
  return Number.isFinite(ms) && Math.abs(ms - item.when) < 20000;
}

/** 已排的提醒和新计划对比：没变的留下，多出来的删掉，新的补上。 */
function reminderDiff(pending, plan) {
  const ours = (pending || []).filter((n) => String(n.identifier || "").startsWith("nufe-kb-"));
  const keep = new Set();
  const create = [];
  for (const item of plan) {
    const found = ours.find((n) => reminderUnchanged(n, item));
    if (found) keep.add(found.identifier);
    else create.push(item);
  }
  const remove = ours.map((n) => n.identifier).filter((id) => id && !keep.has(id));
  return { create, remove };
}

// ======================================================================
// Scriptable 渲染
// ======================================================================

function palette() {
  const dyn = (light, dark) => Color.dynamic(new Color(light), new Color(dark));
  return {
    bg: dyn("#f6f7fb", "#16181d"),
    text: dyn("#1a1d24", "#eef0f5"),
    sub: dyn("#5b6372", "#a3aab8"),
    faint: dyn("#8a91a0", "#6f7685"),
    accent: new Color("#4b63e0"),
    live: new Color("#e03131"),
    warn: new Color("#e8590c"),
    pastBg: dyn("#e6e8ee", "#2a2d34"), // 周视图 / 铺满里已经上过的课
  };
}

function siteUrl() {
  return WIDGET_URL.replace(/\/widget\/[^/]+$/, "/");
}

const FONTS = {
  bold: (s) => Font.boldSystemFont(s),
  semibold: (s) => Font.semiboldSystemFont(s),
  medium: (s) => Font.mediumSystemFont(s),
  regular: (s) => Font.systemFont(s),
};

function styleText(t, { size = 12, weight = "regular", color, lines = 1, scale = 0.8 } = {}) {
  t.font = (FONTS[weight] || FONTS.regular)(size);
  if (color) t.textColor = color;
  t.lineLimit = lines;
  t.minimumScaleFactor = scale;
  return t;
}

function addText(stack, text, opts) {
  return styleText(stack.addText(String(text)), opts);
}

function hstack(parent, { center = true } = {}) {
  const row = parent.addStack();
  if (center) row.centerAlignContent();
  return row;
}

function vstack(parent) {
  const col = parent.addStack();
  col.layoutVertically();
  return col;
}

/** 正在上课：距下课的计时（系统每秒自己走，不用刷新）；下一节：相对时间（“1小时后”）。 */
function addCountdown(stack, lesson, day, opts = {}) {
  if (!day || (lesson.state !== "live" && lesson.state !== "next")) return null;
  const live = lesson.state === "live";
  const row = hstack(stack);
  if (opts.alignRight) row.addSpacer();
  if (live && opts.label !== false) addText(row, "还剩 ", { ...opts, size: opts.size || 11 });
  const d = row.addDate(lessonDate(day.date, live ? lesson.end : lesson.start));
  if (live) d.applyTimerStyle();
  else d.applyRelativeStyle();
  styleText(d, { ...opts, size: opts.size || 11 });
  return row;
}

function header(widget, C, title, subtitle, note, family) {
  const row = hstack(widget);
  addText(row, title, { size: family === "small" ? 13 : 14, weight: "bold", color: C.text });
  if (subtitle) addText(row, `  ${subtitle}`, { size: 11, color: C.sub });
  row.addSpacer();
  if (note) addText(row, note.text, { size: 10, weight: "medium", color: C[note.tone] || C.faint });
}

function daySubtitle(day) {
  return day ? `周${WEEKDAY[day.weekday]} ${shortDate(day.date)}` : "";
}

function weekSubtitle(block) {
  const days = (block && block.days) || [];
  return days.length ? `${shortDate(days[0].date)}–${shortDate(days[days.length - 1].date)}` : "";
}

/** 教室；调过课的附上原来的安排：“B202（原 A101）”。room 可传入缩短后的写法。 */
function roomText(lesson, room = lesson.room) {
  if (!lesson.was) return room || "";
  return room ? `${room}（${lesson.was}）` : lesson.was;
}

/**
 * 系统字体 SF 半粗体（小字号光学尺寸）每个字符的宽度，单位是字号（em）。
 * 由 scripts/measure_sf_widths.py 从 macOS 自带的同一套字体量出；脚本里所有字重都按最宽的半粗体估。
 */
const SF_WIDTHS = { "0": 0.665, "1": 0.494, "2": 0.628, "3": 0.653, "4": 0.671, "5": 0.647, "6": 0.667, "7": 0.592, "8": 0.674, "9": 0.667, a: 0.576, b: 0.638, c: 0.577, d: 0.638, e: 0.59, f: 0.391, g: 0.632, h: 0.616, i: 0.272, j: 0.272, k: 0.58, l: 0.279, m: 0.909, n: 0.611, o: 0.609, p: 0.633, q: 0.633, r: 0.415, s: 0.551, t: 0.395, u: 0.611, v: 0.568, w: 0.82, x: 0.56, y: 0.577, z: 0.556, A: 0.711, B: 0.68, C: 0.732, D: 0.74, E: 0.612, F: 0.588, G: 0.755, H: 0.768, I: 0.3, J: 0.578, K: 0.691, L: 0.585, M: 0.895, N: 0.759, O: 0.781, P: 0.66, Q: 0.781, R: 0.679, S: 0.661, T: 0.65, U: 0.752, V: 0.704, W: 0.994, X: 0.711, Y: 0.688, Z: 0.67, " ": 0.267, ":": 0.329, ".": 0.329, "-": 0.479, "–": 0.611, "+": 0.656, "(": 0.412, ")": 0.412, "/": 0.324, "·": 0.329 };
// 小字号的字距比字形本身略宽，“粗体文本”辅助功能也会加宽：西文统一多估 6%。汉字（苹方）一个字号宽
const WIDTH_MARGIN = 1.06;
const LINE_RATIO = 1.2;       // SF 行高 1.178 个字号
const CJK_LINE_RATIO = 1.42;  // 带汉字的行由苹方撑高：1.40 个字号（按 1.2 估会少算，系统就从课名里砍一行）

function isWide(ch) {
  return ch.charCodeAt(0) >= 0x2e80;
}

/**
 * 估一行字的宽度（pt）。Scriptable 量不了文字，只能按字符查表估，宁可估宽：估窄了会被截成“…”，估宽了只是多折一行。
 */
function textWidth(text, size) {
  let w = 0;
  for (const ch of String(text || "")) w += isWide(ch) ? 1 : (SF_WIDTHS[ch] || 0.75) * WIDTH_MARGIN;
  return w * size;
}

/** 估几行字的高度（pt）：有汉字的按苹方行高，纯西文按 SF。 */
function lineHeight(text, size, lines = 1) {
  return size * ([...String(text || "")].some(isWide) ? CJK_LINE_RATIO : LINE_RATIO) * lines;
}

// 不能放在行首的标点（系统折行时会带上前一个字一起换行）、不能放在行尾的开括号
const NO_LINE_START = "）】」』》〉，。、：；！？·)]}%,.:;!?";
const NO_LINE_END = "（【「『《〈([{";

/**
 * 切成折行时不能拆开的小段：汉字一个字一段；连着的字母数字（“Python”“Z4-106”）一段；
 * 行首禁则的标点粘在前一段后面，开括号粘在后一段前面——和系统排版一样。
 */
function breakUnits(line) {
  const out = [];
  let glue = "";
  for (const ch of line) {
    const last = out[out.length - 1];
    if (glue) {
      glue += ch;
      if (!NO_LINE_END.includes(ch)) {
        out.push(glue);
        glue = "";
      }
    } else if (NO_LINE_END.includes(ch)) {
      glue = ch;
    } else if (last !== undefined && (NO_LINE_START.includes(ch) || (/[A-Za-z0-9\-]/.test(ch) && /[A-Za-z0-9\-]$/.test(last)))) {
      out[out.length - 1] = last + ch;
    } else {
      out.push(ch);
    }
  }
  if (glue) out.push(glue);
  return out;
}

/** 估一段字在这么宽的格子里折成几行（最多 max 行）：按不能拆开的小段逐个排，太长的一段只好按字拆。 */
function linesNeeded(text, width, size, max = 3) {
  let lines = 0;
  for (const line of String(text || "").split("\n")) {
    lines += 1;
    let w = 0;
    for (const unit of breakUnits(line)) {
      const uw = textWidth(unit, size);
      if (uw > width) {
        // 一整段比一行还宽：系统按字拆开
        for (const ch of unit) {
          const cw = textWidth(ch, size);
          if (w > 0 && w + cw > width) {
            lines += 1;
            w = 0;
          }
          w += cw;
        }
        continue;
      }
      if (w > 0 && w + uw > width) {
        lines += 1;
        w = 0;
      }
      w += uw;
    }
  }
  return Math.min(max, Math.max(1, lines));
}

/**
 * 窄格子里的教室：一行放不下时去掉楼名，只留编号（“德业楼Z4-106” → “Z4-106”），
 * 免得被截成“德业楼Z…”而看不到房间号。编号里没有字母的（“食工楼203”）去掉楼名就认不出了，保持原样。
 */
function fitRoom(room, width, size) {
  if (!room || textWidth(room, size) <= width) return room || "";
  return room.replace(/^[\u4e00-\u9fff]+(?=[A-Za-z])/, "") || room;
}

/** 教室分两行写全：“德业楼\nZ4-106”。一行放得下、或拆不开时返回 null。 */
function splitRoom(room, width, size) {
  const short = fitRoom(room, width, size);
  if (!room || short === room) return null;
  return `${room.slice(0, room.length - short.length)}\n${short}`;
}

const CHIP_SCALES = [1, 0.9, 0.8];  // 卡片字号最多缩到 0.8 倍，再小就看不清
const CHIP_SLACK = 1;               // 行高估得已经偏高（苹方 1.42 倍、实测约 1.38–1.40 倍），每张卡片再留 1pt

/**
 * 一张课程卡片怎么排：依次试几档字号，每档按优先级往格子里放——
 *   课名第一行 → 教室编号 → 课名写全 → 开始时间 → 结束时间（一行放不下就分两行）→ 教室楼名 → 教师，
 * 取写得最全的一档（看 level），一样全就取字大的。开始时间已经准确地标在左边时间轴上、卡片的位置和长短也是按真实时间画的，
 * 所以卡片上的时间排在课名后面；needTime：时间轴上没标出这节课的开始时间（挨得太近被省掉），开始时间排到最前，
 * 保证每节课的开始时间要么在轴上、要么在卡片上，而且是准的。
 * 起止时间单独按宽度定字号（最多小 20%），放不下再分两行。楼名和教师不计分：不为它们缩字，放得下才写。
 * 所有文字都按估出来的宽度和行数排好，不靠系统自动缩字（缩到下限还放不下就会截成“…”）。
 * 返回的 left 是估计还剩下的高度，chipBody 用定长空白把内容顶到上面。
 * sizes：{ time, name, room } 的基准字号；padV：卡片上下内边距之和。
 */
function chipPlan(lesson, name, { width, height, padV, sizes, room = true, teacher = false, needTime = false, scales = CHIP_SCALES }) {
  const inner = width - 7; // 左右内边距 6pt，再留 1pt：字宽是估的
  const mark = lesson.changed ? " 调" : "";
  const fullRoom = room ? roomText(lesson) : "";
  let best = null;
  for (const scale of scales) {
    const sz = { time: sizes.time * scale, name: sizes.name * scale, room: sizes.room * scale };
    let left = height - padV - CHIP_SLACK - lineHeight(name, sz.name);
    const take = (h) => {
      if (h > left + 0.5) return false;
      left -= h;
      return true;
    };
    const plan = { scale, sz, time: "", timeSize: sz.time, timeLines: 1, nameLines: 1, nameFull: false, room: "", roomLines: 1, teacher: false, score: 0 };
    // 时间的字号按宽度算：放不下就缩，最多缩到基准的 70%，再小就不写
    const fitTime = (...parts) => Math.min(sz.time, ...parts.map((t) => inner / textWidth(t, 1)));
    const addTime = () => {
      const size = fitTime(`${lesson.start}${mark}`);
      if (size < sizes.time * 0.7 || !take(lineHeight(lesson.start, size))) return;
      plan.time = `${lesson.start}${mark}`;
      plan.timeSize = size;
      plan.score += needTime ? 32 : 4;
    };
    if (needTime) addTime();
    if (fullRoom) {
      // 先只放编号（“Z4-106”），楼名最后有空再补：楼名不该挤掉课名的第二行
      const code = roomText(lesson, fitRoom(lesson.room, 0, sz.room));
      const lines = linesNeeded(code, inner, sz.room, 2);
      if (take(lineHeight(code, sz.room, lines))) Object.assign(plan, { room: code, roomLines: lines, score: plan.score + 16 });
    }
    const need = linesNeeded(name, inner, sz.name, 6);
    // 课名多写一行也算分（比卡片上的时间重要：时间轴上已经有了），免得为了挤进时间把课名砍成一行
    while (plan.nameLines < need && take(lineHeight(name, sz.name))) {
      plan.nameLines += 1;
      plan.score += 5;
    }
    if (plan.nameLines >= need) {
      plan.nameFull = true;
      plan.score += 8;
    }
    if (!needTime) addTime();
    if (plan.time) {
      // 起止写一行：字号按宽度算出来，最多比基准小 20%，再小就分两行。门槛按基准字号算，同一块小组件里各卡片写法一致
      const one = `${lesson.start}–${lesson.end}${mark}`;
      const fit = inner / textWidth(one, 1);
      const twoSize = fitTime(`${lesson.start}–`, `${lesson.end}${mark}`);
      if (fit >= sizes.time * 0.8) {
        left += lineHeight(lesson.start, plan.timeSize) - lineHeight(lesson.start, Math.min(sz.time, fit));
        plan.time = one;
        plan.timeSize = Math.min(sz.time, fit);
        plan.score += 2;
      } else if (twoSize >= sizes.time * 0.7 && take(lineHeight(lesson.end, twoSize) * 2 - lineHeight(lesson.start, plan.timeSize))) {
        plan.time = `${lesson.start}–\n${lesson.end}${mark}`;
        plan.timeSize = twoSize;
        plan.timeLines = 2;
        plan.score += 2;
      } else if (!needTime && fitTime(`–${lesson.end}${mark}`) >= sizes.time * 0.7) {
        // 开始时间就标在左边时间轴上、和卡片顶边对齐，卡片上只写“–09:45”：一行就够，下课时间也不丢
        const size = fitTime(`–${lesson.end}${mark}`);
        left += lineHeight(lesson.start, plan.timeSize) - lineHeight(lesson.end, size);
        plan.time = `–${lesson.end}${mark}`;
        plan.timeSize = size;
        plan.score += 1;
      }
    }
    if (plan.room && plan.room !== fullRoom) {
      // 补楼名：一行写得下就写一行（“德业楼Z4-106”），否则楼名单独一行（“德业楼\nZ4-106”）
      const two = splitRoom(lesson.room, 0, sz.room);
      const options = [[fullRoom, linesNeeded(fullRoom, inner, sz.room, 3)], two && [roomText(lesson, two), linesNeeded(roomText(lesson, two), inner, sz.room, 3)]]
        .filter((o) => o && o[1] <= (o[0].includes("\n") ? 2 : 1));
      for (const [text, lines] of options) {
        if (take(lineHeight(text, sz.room, lines) - lineHeight(plan.room, sz.room, plan.roomLines))) {
          plan.room = text;
          plan.roomLines = lines;
          plan.score += 1;
          break;
        }
      }
    }
    if (teacher && lesson.teachers && textWidth(lesson.teachers, sz.room) <= inner && take(lineHeight(lesson.teachers, sz.room))) plan.teacher = true;
    plan.left = left;
    // 写得多全：0 全写（起止时间、课名、教室带楼名）、1 省楼名、2 只写开始时间、3 不写时间、4 课名只写一部分
    const roomOk = !fullRoom || plan.room;
    const roomFull = !fullRoom || plan.room === fullRoom || plan.room.includes("\n");
    const ended = plan.time.includes("–");
    plan.level = !plan.nameFull || !roomOk ? 4 : !plan.time ? 3 : !ended ? 2 : !roomFull ? 1 : 0;
    // 先比写得全不全，再比分数（课名折的行数多也加分，只在都写不全时用来挑），一样就取字大的
    if (!best || plan.level < best.level || (plan.level === best.level && plan.score > best.score)) best = plan;
  }
  return best;
}

/**
 * 一张卡片在某档字号下写到某个详细程度（chipPlan 的 level）至少要多高（pt）：在高度上二分找。
 * 字号再小宽度也放不下（比如时间在窄列里缩到下限还写不下一行）就返回 Infinity。
 */
function chipNeed(lesson, name, opts, fontScale, level) {
  const ok = (height) => chipPlan(lesson, name, { ...opts, height, scales: [fontScale] }).level <= level;
  let hi = 400;
  if (!ok(hi)) return Infinity;
  let lo = 0;
  for (let i = 0; i < 12; i += 1) {
    const mid = (lo + hi) / 2;
    if (ok(mid)) hi = mid;
    else lo = mid;
  }
  return hi;
}

/** 按 chipPlan 把卡片里的字写进去。 */
function chipBody(chip, C, lesson, name, plan, nameWeight) {
  const { sz } = plan;
  // 上过的课整张灰掉（调过的也不再标橙色）；“调”字还留着
  const past = lesson.state === "past";
  if (plan.time) {
    addText(chip, plan.time, {
      size: plan.timeSize, weight: "semibold", color: past ? C.sub : lesson.changed ? C.warn : tintText(lesson.color), lines: plan.timeLines, scale: 0.9,
    });
  }
  // 没地方写时间时，调课标记挂在课名后面；课名写不全时允许再缩一些，免得只剩半截
  addText(chip, !plan.time && lesson.changed ? `${name}·调` : name, {
    size: sz.name, weight: nameWeight, color: past ? C.sub : lesson.changed ? C.warn : C.text, lines: plan.nameLines, scale: plan.nameFull ? 0.9 : 0.7,
  });
  if (plan.room) addText(chip, plan.room, { size: sz.room, color: C.sub, lines: plan.roomLines, scale: 0.9 });
  if (plan.teacher) addText(chip, lesson.teachers, { size: sz.room, color: past ? C.sub : C.faint, scale: 0.9 });
  // 把内容顶到上面：用定长空白而不是 addSpacer()——弹性 Spacer 自带约 8pt 最小高度，
  // 格子排得满时系统会从课名里砍掉一行给它（“经济学…”就是这么来的）
  if (plan.left >= 1) chip.addSpacer(Math.floor(plan.left));
}

function lessonMeta(lesson, showTeacher) {
  return [`${lesson.start}–${lesson.end}`, roomText(lesson), showTeacher ? lesson.teachers : ""].filter(Boolean).join(" · ");
}

function lessonRow(widget, C, lesson, { compact = false, showTeacher = false, showState = true, day, url } = {}) {
  const row = hstack(widget);
  if (url) row.url = url;
  const bar = row.addStack();
  bar.size = new Size(3, compact ? 26 : 32);
  bar.cornerRadius = 1.5;
  bar.backgroundColor = new Color(lesson.color || "#4b63e0");
  row.addSpacer(7);
  const body = vstack(row);
  const title = hstack(body);
  addText(title, lesson.name, { size: compact ? 12 : 13, weight: "semibold", color: C.text });
  if (lesson.changed) addText(title, " 调", { size: compact ? 10 : 11, weight: "bold", color: C.warn });
  addText(body, lessonMeta(lesson, showTeacher), { size: compact ? 10 : 11, color: lesson.changed ? C.warn : C.sub });
  row.addSpacer();
  if (showState && (lesson.state === "live" || lesson.state === "next")) {
    const side = vstack(row);
    const tagRow = hstack(side);
    tagRow.addSpacer();
    addText(tagRow, lesson.state === "live" ? "上课中" : "下一节", {
      size: 10, weight: "semibold", color: lesson.state === "live" ? C.live : C.accent,
    });
    addCountdown(side, lesson, day, { size: 10, color: C.sub, label: false, alignRight: true });
  }
}

function cancelledText(list) {
  return `停课：${list.map((c) => `${c.name} ${c.start}`).join("、")}`;
}

function centered(widget, C, text, size = 13) {
  widget.addSpacer();
  const row = hstack(widget);
  row.addSpacer();
  addText(row, text, { size, weight: "medium", color: C.sub, lines: 2 });
  row.addSpacer();
  widget.addSpacer();
}

function examInfo(payload) {
  const exam = payload && payload.next_exam;
  if (!exam || !exam.course || !exam.start_at) return null;
  const at = new Date(exam.start_at);
  if (Number.isNaN(at.getTime())) return null;
  return exam;
}

function renderExam(widget, C, exam) {
  widget.addSpacer(8);
  addText(widget, `${exam.type || "考试"} · 下一场`, { size: 11, weight: "semibold", color: C.warn });
  addText(widget, exam.course, { size: 15, weight: "semibold", color: C.text, lines: 2 });
  addText(widget, exam.time || exam.start_at.replace("T", " ").slice(0, 16), { size: 11, color: C.sub });
  addText(widget, [exam.campus, exam.room || exam.building, exam.seat_no != null ? `座位 ${exam.seat_no}` : ""].filter(Boolean).join(" · "), { size: 10, color: C.sub, lines: 2 });
  // Scriptable 的 Date 文本由系统维护相对倒计时。
  const stack = hstack(widget);
  const value = stack.addDate(new Date(exam.start_at));
  value.applyRelativeStyle();
  styleText(value, { size: 11, color: C.warn });
  widget.addSpacer();
}

function renderList(widget, C, plan, family, payload) {
  const large = family === "large" || family === "extraLarge";
  const small = family === "small";
  const max = large ? 7 : small ? 2 : 3;
  const compact = family === "medium" || small;
  const base = siteUrl();
  const cancelled = plan.cancelled || [];
  if (plan.lessons.length) {
    // 只有中号需要给停课让出第三行。小号保留两节课，停课单独放在底部。
    const limit = family === "medium" && cancelled.length ? max - 1 : max;
    const shown = plan.lessons.slice(0, limit);
    const rest = plan.lessons.length - shown.length;
    // 两节课加停课提示约需 143pt，再加“还有 N 节”约需 157pt。小屏放不下时收紧留白。
    const tight = small && cancelled.length && shown.length === 2 && widgetSize(family).h < (rest > 0 ? 158 : 144);
    if (tight) widget.setPadding(8, 14, 8, 14);
    widget.addSpacer(tight ? 3 : 8);
    shown.forEach((lesson, i) => {
      if (i) widget.addSpacer(compact ? 5 : 8);
      lessonRow(widget, C, lesson, { compact, showTeacher: !compact, showState: !small, day: plan.day, url: siteLink(base, payload, plan.day) });
    });
    if (tight && rest > 0) widget.addSpacer(3);
    else widget.addSpacer();
    if (cancelled.length) addText(widget, cancelledText(cancelled), { size: 10, weight: "medium", color: C.warn });
    if (rest > 0) addText(widget, `还有 ${rest} 节`, { size: 10, color: C.faint });
    return;
  }
  if (plan.preview) {
    widget.addSpacer(6);
    addText(widget, plan.empty, { size: 12, weight: "medium", color: C.sub });
    if (cancelled.length) addText(widget, cancelledText(cancelled), { size: 10, weight: "medium", color: C.warn });
    widget.addSpacer(6);
    addText(widget, plan.preview.title, { size: 11, weight: "semibold", color: C.faint });
    widget.addSpacer(4);
    const url = siteLink(base, payload, plan.preview.day);
    plan.preview.lessons.slice(0, max - 1).forEach((lesson, i) => {
      if (i) widget.addSpacer(5);
      lessonRow(widget, C, lesson, { compact: true, url });
    });
    widget.addSpacer();
    return;
  }
  if (cancelled.length) {
    widget.addSpacer();
    addText(widget, plan.empty, { size: 13, weight: "medium", color: C.sub });
    addText(widget, cancelledText(cancelled), { size: 11, weight: "medium", color: C.warn, lines: 2 });
    widget.addSpacer();
    return;
  }
  const exam = examInfo(payload);
  if (exam) {
    centered(widget, C, plan.empty);
    renderExam(widget, C, exam);
    return;
  }
  centered(widget, C, plan.empty);
}

function renderSmall(widget, C, plan, payload) {
  const focus = plan.lessons.find((l) => l.state === "live" || l.state === "next") || plan.lessons[0];
  const cancelled = plan.cancelled || [];
  if (!focus) {
    const exam = examInfo(payload);
    if (exam) {
      centered(widget, C, plan.empty, 12);
      renderExam(widget, C, exam);
      return;
    }
    if (plan.preview) {
      widget.addSpacer(6);
      addText(widget, plan.empty, { size: 11, color: C.sub, lines: 2 });
      if (cancelled.length) addText(widget, cancelledText(cancelled), { size: 10, color: C.warn });
      widget.addSpacer();
      const first = plan.preview.lessons[0];
      addText(widget, `${plan.preview.title.replace(" · ", " ")} ${first.start}`, { size: 11, weight: "semibold", color: C.faint, scale: 0.6 });
      addText(widget, first.name, { size: 14, weight: "bold", color: C.text, lines: 2 });
      return;
    }
    if (cancelled.length) {
      widget.addSpacer();
      addText(widget, plan.empty, { size: 12, weight: "medium", color: C.sub });
      addText(widget, cancelledText(cancelled), { size: 11, weight: "medium", color: C.warn, lines: 3 });
      widget.addSpacer();
      return;
    }
    centered(widget, C, plan.empty, 12);
    return;
  }
  widget.addSpacer();
  const tagRow = hstack(widget);
  const tag = focus.state === "live" ? "上课中" : focus.state === "next" ? "下一节" : "";
  if (tag) addText(tagRow, tag, { size: 11, weight: "semibold", color: focus.state === "live" ? C.live : C.accent });
  if (focus.changed) addText(tagRow, tag ? " · 调课" : "调课", { size: 11, weight: "semibold", color: C.warn });
  addText(widget, `${focus.start}–${focus.end}`, { size: 18, weight: "bold", color: C.text, scale: 0.6 });
  addText(widget, focus.name, { size: 14, weight: "semibold", color: new Color(focus.color || "#4b63e0"), lines: 2 });
  if (roomText(focus)) addText(widget, roomText(focus), { size: 11, color: focus.changed ? C.warn : C.sub });
  addCountdown(widget, focus, plan.day, { size: 11, color: C.sub });
  const others = plan.lessons.length - 1;
  widget.addSpacer();
  if (cancelled.length) addText(widget, cancelledText(cancelled), { size: 10, color: C.warn });
  else if (others > 0) addText(widget, `之后还有 ${others} 节`, { size: 10, color: C.faint });
}

/** 课程色做文字：深色模式下调亮一些，免得深蓝 / 深紫的时间在黑底上看不清。 */
function mixHex(hex, other, t) {
  const parse = (h) => [1, 3, 5].map((i) => parseInt(String(h).slice(i, i + 2), 16) || 0);
  const [a, b] = [parse(hex), parse(other)];
  return `#${a.map((v, i) => Math.round(v + (b[i] - v) * t).toString(16).padStart(2, "0")).join("")}`;
}

function tintText(hex) {
  const base = /^#[0-9a-f]{6}$/i.test(String(hex)) ? hex : "#4b63e0";
  return Color.dynamic(new Color(base), new Color(mixHex(base, "#ffffff", 0.4)));
}

/** 卡片基准字号：中号小一档；列宽富余（5 列、大屏）时最多放大 12%，窄列靠 chipPlan 自己往下缩。 */
function chipSizes(large, colW) {
  const k = Math.min(1.12, Math.max(1, colW / 52));
  const base = large ? { time: 9, name: 10, room: 8.5 } : { time: 8.5, name: 9.5, room: 8 };
  return { time: base.time * k, name: base.name * k, room: base.room * k };
}

/** 课程卡片排版用的参数（chipPlan / chipNeed 共用，排版时算的高度和画出来的才对得上）。 */
function chipOptions(large, width) {
  return { width, padV: 3, sizes: chipSizes(large, width), teacher: large };
}

/** 卡片名字：撞课时后面注“+1”。 */
function chipName(lesson, more) {
  return `${lesson.name}${more ? ` +${more}` : ""}`;
}

/** 停课卡片的字：“停 课名”，最多 3 行。 */
function cancelledLines(c, width, height = Infinity) {
  const text = `停 ${c.name}`;
  const lines = Math.max(1, Math.min(linesNeeded(text, width - 6, 9, 3), Math.floor((height - 5 - CHIP_SLACK) / lineHeight(text, 9))));
  return { text, lines };
}

function lessonChip(cell, C, lesson, { width, height, large, more, needTime }) {
  const tint = new Color(lesson.color || "#4b63e0");
  const chip = vstack(cell);
  chip.size = new Size(width, height);
  chip.setPadding(2, 4, 1, 2); // 上下边距压到 3pt：两节课的格子只有 35pt 上下，多 2pt 就能多写一行课名
  chip.cornerRadius = 6;
  chip.backgroundColor = lesson.state === "past" ? C.pastBg : new Color(lesson.color || "#4b63e0", 0.2);
  if (lesson.state === "live" || (lesson.changed && lesson.state !== "past")) {
    chip.borderColor = lesson.state === "live" ? tint : C.warn;
    chip.borderWidth = 1.5;
  }
  const name = chipName(lesson, more);
  const plan = chipPlan(lesson, name, { ...chipOptions(large, width), height, needTime });
  chipBody(chip, C, lesson, name, plan, "semibold");
}

function cancelledChip(cell, C, c, { width, height }) {
  const chip = vstack(cell);
  chip.size = new Size(width, height);
  chip.setPadding(3, 4, 2, 2);
  chip.cornerRadius = 6;
  chip.borderColor = C.warn;
  chip.borderWidth = 1;
  const { text, lines } = cancelledLines(c, width, height);
  addText(chip, text, { size: 9, weight: "medium", color: C.warn, lines, scale: 0.8 });
  // 定长空白把字顶到上面（弹性 Spacer 的最小高度会挤掉字，原因同 chipBody）
  const left = height - 5 - CHIP_SLACK - lineHeight(text, 9, lines);
  if (left >= 1) chip.addSpacer(Math.floor(left));
}

/** 时间轴宽度：放得下最宽的“00:00”，再加列间距和 1pt 余量。 */
function axisWidth(size, gap) {
  return Math.ceil(textWidth("00:00", size)) + gap + 1;
}

/**
 * 周视图（scale "unit"）和铺满（scale "time"）：左边是时间轴，每天一列，课画在它真实的起止位置。
 * 周视图按节次——每节一样高，轴上写开始时间，放得下时在下面注“第几节”；铺满按真实时长。
 * 布局全部按本机小组件尺寸算（widgetSize），格子里只用定长空白，不用弹性 Spacer。
 */
function renderGrid(widget, C, columns, family, payload, size, scale) {
  const large = family === "large" || family === "extraLarge";
  // 星期行不再带日期：标题栏已经写了“11/2–11/8”，这 11pt 留给课程卡片把字写全
  const showDate = false;
  const gap = 3;
  const axisSize = large ? 9 : 8.5;
  const axisW = axisWidth(axisSize, gap);
  const contentW = size.w - 28;
  const colW = Math.floor((contentW - axisW - columns.length * gap) / Math.max(columns.length, 1));
  // 内容区高度：去掉内边距、标题栏、星期行，再留 4pt 余量
  const gridH = Math.max(60, size.h - 26 - 18 - 6 - (showDate ? 26 : 15) - 4 - 4);
  // 按内容排：每张卡片要多高由它的字决定（画的时候卡片比格子矮 1.5pt，留一条缝）
  const need = (it, fontScale, level) => 1.5 + (it.kind === "lesson"
    ? chipNeed(it.item, chipName(it.item, it.more), chipOptions(large, colW), fontScale, level)
    : (() => {
      const { text, lines } = cancelledLines(it.item, colW);
      return 5 + CHIP_SLACK + lineHeight(text, 9, level >= 4 ? 1 : lines);
    })());
  const layout = gridLayout(columns, gridH, { scale, need });
  const base = siteUrl();

  widget.addSpacer(6);
  const head = widget.addStack();
  head.spacing = gap;
  head.addSpacer(axisW);
  for (const col of columns) {
    const cell = vstack(head);
    cell.size = new Size(colW, 0);
    cell.url = siteLink(base, payload, col);
    // 定宽的横排会把文字居中；不用左右两个弹性 Spacer，它们各占至少 8pt，窄列里会把“周一”挤成“…”
    const top = hstack(cell);
    top.size = new Size(colW, 0);
    addText(top, `周${WEEKDAY[col.weekday]}`, {
      size: 11, weight: col.isToday ? "bold" : "medium", color: col.isToday ? C.accent : C.sub,
    });
    if (showDate) {
      const sub = hstack(cell);
      sub.size = new Size(colW, 0);
      addText(sub, shortDate(col.date), { size: 9, color: col.isToday ? C.accent : C.faint });
    }
  }
  widget.addSpacer(4);

  if (!layout.labels.length) {
    centered(widget, C, "这一周没有课", 12);
    return;
  }
  const grid = widget.addStack();
  grid.spacing = gap;
  grid.topAlignContent();
  const axis = vstack(grid);
  axis.size = new Size(axisW - gap, gridH);
  let cursor = 0;
  layout.labels.forEach((label, i) => {
    if (label.top - cursor >= 0.5) axis.addSpacer(label.top - cursor);
    // 标签格里只放文字：弹性 Spacer 自带约 8pt 最小长度，横着会把“13:30”挤成“13:…”，
    // 竖着会把 12pt 高的格子挤得只剩 4pt，数字上下被切掉
    const row = hstack(axis);
    row.size = new Size(axisW - gap, LABEL_H);
    addText(row, label.text, { size: axisSize, weight: "semibold", color: C.sub, scale: 0.9 });
    cursor = label.top + LABEL_H;
    const next = i + 1 < layout.labels.length ? layout.labels[i + 1].top : gridH;
    const unit = label.unit ? `第${label.unit}节` : "";
    if (unit && next - cursor >= LABEL_H && textWidth(unit, 8) <= axisW - gap) {
      const sub = hstack(axis);
      sub.size = new Size(axisW - gap, LABEL_H);
      addText(sub, unit, { size: 8, color: C.faint, scale: 0.9 });
      cursor += LABEL_H;
    }
  });
  if (gridH - cursor >= 1) axis.addSpacer(Math.floor(gridH - cursor));
  columns.forEach((col, i) => {
    const cell = vstack(grid);
    cell.size = new Size(colW, gridH);
    cell.url = siteLink(base, payload, col);
    let y = 0;
    for (const it of layout.cols[i]) {
      if (it.top - y >= 0.5) cell.addSpacer(it.top - y);
      const h = Math.max(10, it.height - 1.5); // 前后两节紧挨着时留一条缝
      if (it.kind === "lesson") {
        lessonChip(cell, C, it.item, { width: colW, height: h, large, more: it.more, needTime: !it.labeled });
      } else {
        cancelledChip(cell, C, it.item, { width: colW, height: h });
      }
      y = it.top + h;
    }
    // 补齐用定长空白：最后一节课排到底时，弹性 Spacer 的最小高度会把整列往上挤，和时间轴对不齐
    if (gridH - y >= 1) cell.addSpacer(Math.floor(gridH - y));
  });
}

function widgetSize(family) {
  try {
    const s = typeof Device !== "undefined" && typeof Device.screenSize === "function" ? Device.screenSize() : null;
    return widgetSizeFor(s ? { w: s.width, h: s.height } : null, family);
  } catch (_) {
    return widgetSizeFor(null, family);
  }
}

function renderAccessory(widget, plan, family, payload) {
  const focus = plan.lessons.find((l) => l.state === "live" || l.state === "next");
  const exam = !focus ? examInfo(payload) : null;
  const mark = focus && focus.changed ? "（调）" : "";
  if (family === "accessoryInline") {
    widget.addText(focus ? `${focus.start} ${focus.name}${mark}${focus.room ? ` @${focus.room}` : ""}` : exam ? `${exam.time || "考试"} ${exam.course}` : plan.empty || "今天没有课");
    return;
  }
  if (family === "accessoryCircular") {
    // 上课中 → 下课时间；有下一节 → 上课时间；今天没了 → 下次上课那天的第一节
    const first = !focus && plan.preview ? plan.preview.lessons[0] : null;
    const label = focus ? (focus.changed ? "调课" : focus.state === "live" ? "下课" : "上课")
      : first ? `周${WEEKDAY[plan.preview.day.weekday]}` : exam ? "考试" : "";
    const value = focus ? (focus.state === "live" ? focus.end : focus.start) : first ? first.start : exam ? exam.start_at.slice(11, 16) : "—";
    if (label) addText(widget, label, { size: 10 }).centerAlignText();
    addText(widget, value, { size: 14, weight: "bold" }).centerAlignText();
    return;
  }
  if (!focus) {
    addText(widget, plan.empty || "今天没有课", { size: 13, weight: "semibold" });
    if (plan.cancelled && plan.cancelled.length) addText(widget, cancelledText(plan.cancelled), { size: 11 });
    else if (plan.preview) {
      addText(widget, plan.preview.title, { size: 11 });
      addText(widget, `${plan.preview.lessons[0].start} ${plan.preview.lessons[0].name}`, { size: 12 });
    }
    if (exam) {
      addText(widget, `${exam.type || "考试"} ${exam.course}`, { size: 12, weight: "semibold" });
      addText(widget, `${exam.time || exam.start_at} ${exam.room || ""}`, { size: 11 });
    }
    return;
  }
  addText(widget, `${focus.state === "live" ? "上课中" : focus.start} ${focus.name}${mark}`, { size: 13, weight: "semibold" });
  addText(widget, [focus.room, focus.was, `${focus.start}–${focus.end}`].filter(Boolean).join(" · "), { size: 12 });
  addCountdown(widget, focus, plan.day, { size: 12 });
}

function errorWidget(message) {
  const C = palette();
  const widget = new ListWidget();
  widget.backgroundColor = C.bg;
  addText(widget, "南财课表", { size: 13, weight: "bold", color: C.text });
  widget.addSpacer();
  addText(widget, message, { size: 12, color: C.sub, lines: 4 });
  widget.addSpacer();
  widget.refreshAfterDate = new Date(Date.now() + MAX_REDRAW_MS);
  if (/^https?:\/\//.test(WIDGET_URL)) widget.url = siteUrl();
  return widget;
}

/** 在 Scriptable 里运行本脚本的链接（点按小组件 → 重排提醒）。 */
function runScriptUrl() {
  const name = typeof Script !== "undefined" && typeof Script.name === "function" ? Script.name() : "";
  return name ? `scriptable:///run/${encodeURIComponent(name)}` : "";
}

/** opts.resync：课表变了而本机提醒还是旧的——提示，并让点按直接回到 Scriptable 重排。 */
function buildWidget(payload, { family, mode, offline, resync = false, smallList = false, nowMs = Date.now() }) {
  const C = palette();
  const now = shanghaiNow(nowMs);
  const widget = new ListWidget();
  const accessory = String(family).startsWith("accessory");
  if (!accessory) {
    widget.backgroundColor = C.bg;
    widget.setPadding(14, 14, 12, 14);
  }
  widget.refreshAfterDate = new Date(nextRefreshMs(payload, now));
  const base = siteUrl();
  const rerun = resync ? runScriptUrl() : "";

  if (mode === "week" || mode === "full") {
    const { title, block } = weekToShow(payload, now);
    const columns = weekColumns(block, now);
    const changed = columns.some((col) => showsChanges(col.lessons, col.cancelled));
    widget.url = rerun || siteLink(base, payload, block.days && block.days[0], "week");
    header(widget, C, title, weekSubtitle(block),
      headerNote(payload, offline, block.days && block.days[0], family, { changed, resync: Boolean(rerun), nowMs }), family);
    renderGrid(widget, C, columns, family, payload, widgetSize(family), mode === "full" ? "time" : "unit");
    return widget;
  }

  const plan = buildPlan(payload, mode, now);
  widget.url = rerun || siteLink(base, payload, plan.lessons.length ? plan.day : (plan.preview && plan.preview.day) || plan.day);
  if (accessory) {
    renderAccessory(widget, plan, family, payload);
    return widget;
  }
  header(widget, C, plan.title, daySubtitle(plan.day),
    headerNote(payload, offline, plan.day, family, { changed: planHasChanges(plan), resync: Boolean(rerun), nowMs }), family);
  if (family === "small" && !smallList) renderSmall(widget, C, plan, payload);
  else renderList(widget, C, plan, family, payload);
  return widget;
}

// ======================================================================
// 读写数据：课表 JSON、离线缓存、本机状态
// ======================================================================

function localFile(name, durable) {
  const fm = FileManager.local();
  return { fm, path: fm.joinPath(durable ? fm.libraryDirectory() : fm.cacheDirectory(), name) };
}

function readJsonFile(name, durable) {
  const { fm, path } = localFile(name, durable);
  if (!fm.fileExists(path)) return null;
  try {
    return JSON.parse(fm.readString(path));
  } catch (_) {
    return null; // 坏了就当没有
  }
}

function writeJsonFile(name, data, durable) {
  const { fm, path } = localFile(name, durable);
  fm.writeString(path, JSON.stringify(data));
}

const CACHE_FILE = () => cacheName(WIDGET_URL);
// 本机状态（提醒分钟数等）要熬过更新脚本：缓存目录系统随时会清，所以放 Library；
// 文件名按网站算而不是带 token 的链接，重新生成链接、粘贴新脚本后还是同一份。
const STATE_FILE = () => cacheName(siteUrl()).replace(/\.json$/, ".state.json");
const LEGACY_STATE_FILE = () => cacheName(WIDGET_URL).replace(/\.json$/, ".state.json"); // 旧脚本放在缓存目录的

function readState() {
  return readJsonFile(STATE_FILE(), true) || readJsonFile(LEGACY_STATE_FILE());
}

function updateState(changes) {
  writeJsonFile(STATE_FILE(), { ...readState(), ...changes }, true);
}

/** 从网站复制的脚本才有代抓密钥；靠旧脚本自我更新来的没有，课表由服务器拉取。 */
function hasFetchKey() {
  return /^[A-Za-z0-9_-]{43}$/.test(FETCH_KEY); // HMAC-SHA256 的 base64url；模板占位符不算
}

function needsFetchKey(payload) {
  return Boolean(payload.fetch_key_required) && !hasFetchKey();
}

/** 只请求一次：快上课时的确认由服务器按“出门前检查点”安排，脚本不必再追加请求。 */
async function readFeed(url) {
  const req = new Request(url);
  req.timeoutInterval = 12;
  req.headers = { "Cache-Control": "no-cache", ...(hasFetchKey() ? { "X-Widget-Key": FETCH_KEY } : {}) };
  const text = await req.loadString();
  const status = req.response && req.response.statusCode;
  if (status === 404) return { error: "小组件链接已失效：请到网站设置里重新生成，并重新复制脚本" };
  let data = null;
  try {
    data = JSON.parse(text);
  } catch (_) {
    // 反向代理的错误页之类：按连不上处理，退回缓存
  }
  if (!data || data.v !== 1) throw new Error(`unexpected response ${status}`);
  return { data };
}

// ---- 手机代抓：用这台手机的网络向教务要课表，交给服务器解析 ----
//
// 服务器到期时在 JSON 里带一个 fetch 任务（只有教务域名的 cookie，统一身份认证的凭据不下发）。
// 这样学校看到的是你自己手机的 IP，本站服务器少访问学校；任何一步不顺就如实上报，由服务器兜底。

function uploadUrl(url) {
  return String(url).replace(/\.json(\?.*)?$/, "/upload");
}

/** 被踢回统一身份认证或教务自己的登录页：教务会话过期了，续期只能服务器做。 */
function isLoginUrl(url, hosts) {
  const m = /^https?:\/\/([^/:?#]+)(?::\d+)?([^?#]*)/i.exec(String(url || ""));
  if (!m) return false;
  const host = m[1].toLowerCase();
  const path = (m[2] || "/").replace(/\/+$/, "");
  return (hosts || []).includes(host) || (host === "jwxt.nufe.edu.cn" && path === "/student/login");
}

/** 只往教务发：任务地址和每一跳都得是 https://jwxt.nufe.edu.cn，cookie 不会被带到别处。 */
function jwxtUrl(url) {
  return /^https:\/\/jwxt\.nufe\.edu\.cn(?:[/?][^\s\\#]*)?$/i.test(String(url || ""));
}

/** 把 Location 解析成绝对地址（学校常回相对路径）。 */
function resolveLocation(base, loc) {
  const s = String(loc || "").trim();
  if (/^[a-z][a-z0-9+.-]*:/i.test(s)) return s;
  if (s.startsWith("//")) return `https:${s}`;
  const origin = (/^https?:\/\/[^/?#]+/i.exec(String(base)) || [""])[0];
  const path = String(base).slice(origin.length).split(/[?#]/)[0] || "/";
  if (s.startsWith("/")) return origin + s;
  if (s.startsWith("?")) return origin + path + s;
  return origin + path.replace(/[^/]*$/, "") + s;
}

function cookieMap(header) {
  const jar = new Map();
  for (const part of String(header || "").split(";")) {
    const i = part.indexOf("=");
    if (i > 0) jar.set(part.slice(0, i).trim(), part.slice(i + 1).trim());
  }
  return jar;
}

function headerValue(headers, name) {
  const key = Object.keys(headers || {}).find((k) => k.toLowerCase() === name);
  return key ? headers[key] : null;
}

/**
 * Request 的 timeoutInterval 只管网络空闲，学校慢慢吐数据时能一直拖下去，
 * 拖过小组件进程的时限就整个被系统杀掉；这里按剩余预算硬性截断。
 */
function bounded(promise, ms) {
  if (typeof Timer === "undefined" || !Timer || !Timer.schedule) return promise;
  let timer = null;
  const alarm = new Promise((_, reject) => {
    timer = Timer.schedule(Math.max(0, ms), false, () => {
      const e = new Error("budget");
      e.budget = true;
      reject(e);
    });
  });
  promise.catch(() => {}); // 被截断后迟到的失败不再有人等
  return Promise.race([promise, alarm]).finally(() => {
    if (timer && typeof timer.invalidate === "function") timer.invalidate();
  });
}

async function delegatedFetch(task, clock = () => Date.now()) {
  const started = clock();
  const out = { id: task.id, final_urls: [], set_cookies: [] };
  const fresh = new Map(); // 这次学校新发的 cookie，后面的请求接着带
  const fail = (error) => ({ id: task.id, error });
  try {
    for (const step of task.steps || []) {
      let url = step.url;
      let res = {};
      let text = "";
      // 跳转自己跟：每一跳先查目的地、再带上最新的 cookie，不依赖 Scriptable 改写跳转请求
      for (let hop = 0; ; hop++) {
        if (isLoginUrl(url, task.login_hosts)) return fail("expired");
        if (!jwxtUrl(url)) return fail("blocked");
        if (hop > DELEGATE_MAX_HOPS) return fail("redirect");
        const left = DELEGATE_BUDGET_MS - (clock() - started);
        if (left <= 0) return fail("timeout");
        const jar = cookieMap(step.cookie);
        for (const [k, v] of fresh) jar.set(k, v);
        const req = new Request(url);
        req.timeoutInterval = 8;
        req.headers = { ...(task.headers || {}), Cookie: [...jar].map(([k, v]) => `${k}=${v}`).join("; ") };
        let target = null;
        req.onRedirect = (next) => {
          target = next && next.url;
          return null;
        };
        text = await bounded(req.loadString(), left);
        res = req.response || {};
        for (const c of res.cookies || []) {
          if (!c || !c.name) continue;
          const domain = String(c.domain || "").replace(/^\./, "").toLowerCase();
          if (domain && domain !== "jwxt.nufe.edu.cn") continue;
          const value = String(c.value == null ? "" : c.value);
          fresh.set(String(c.name), value);
          out.set_cookies.push({ name: String(c.name), value });
        }
        const code = res.statusCode || 200;
        if (code < 300 || code >= 400) break;
        const loc = target || headerValue(res.headers, "location");
        if (!loc) return fail(`http_${code}`);
        url = resolveLocation(url, loc);
      }
      if (isLoginUrl(res.url, task.login_hosts)) return fail("expired");
      if (res.statusCode >= 400) {
        if (step.kind === "detail") continue; // 学期详情只是校历兜底，拿不到不要紧
        return fail(`http_${res.statusCode}`);
      }
      out.final_urls.push(res.url || url);
      if (step.kind === "course") out.course_html = text;
      else if (step.kind === "print") out.print_data = text;
      else if (step.kind === "detail") out.detail = text;
    }
  } catch (e) {
    return fail(e && e.budget ? "timeout" : "network");
  }
  return out;
}

/** 交回结果；服务器回的是最新的小组件数据（入库失败、交给服务器兜底时也照样给）。 */
async function uploadFetch(result) {
  const req = new Request(uploadUrl(WIDGET_URL));
  req.method = "POST";
  req.timeoutInterval = 15;
  req.headers = { "Content-Type": "application/json" };
  req.body = JSON.stringify(result);
  const text = await req.loadString();
  let data = null;
  try {
    data = JSON.parse(text);
  } catch (_) {
    return null;
  }
  return data && data.widget && data.widget.v === 1 ? data.widget : null;
}

/** 有代抓任务就做；返回要用的数据（任务本身含 cookie，绝不写进缓存）。 */
async function withDelegation(data) {
  const task = data.fetch;
  delete data.fetch;
  if (!task || !task.id) return data;
  try {
    return (await uploadFetch(await delegatedFetch(task))) || data;
  } catch (_) {
    return data;
  }
}

async function load() {
  try {
    const got = await readFeed(WIDGET_URL);
    if (got.error) return got;
    got.data = await withDelegation(got.data);
    writeJsonFile(CACHE_FILE(), got.data);
    return { data: got.data, offline: false };
  } catch (_) {
    const cached = readJsonFile(CACHE_FILE());
    if (cached) return { data: cached, offline: true };
    return { error: "暂时连不上南财课表，稍后会自动重试" };
  }
}

/** 按最新课表改本地通知。lead 为 0 时清空本脚本的提醒。记下排好的时刻，小组件据此判断提醒是否过期。 */
async function syncReminders(payload, now, leadMinutes, base) {
  if (typeof Notification === "undefined") return { scheduled: 0, created: 0, removed: 0 };
  const plan = reminderPlan(payload, now, leadMinutes, base);
  const pending = typeof Notification.allPending === "function" ? await Notification.allPending() : [];
  const { create, remove } = reminderDiff(pending, plan);
  if (remove.length && typeof Notification.removePending === "function") await Notification.removePending(remove);
  for (const item of create) {
    const n = new Notification();
    n.identifier = item.id;
    n.title = item.title;
    n.subtitle = item.subtitle;
    n.body = item.body;
    n.sound = "default";
    n.threadIdentifier = "nufe-kebiao";
    if (item.url) n.openURL = item.url;
    n.setTriggerDate(new Date(item.when));
    await n.schedule();
  }
  updateState({ remindSyncedAt: leadMinutes > 0 ? now.ms / 1000 : null, lead: leadMinutes });
  return { scheduled: plan.length, created: create.length, removed: remove.length };
}

function remindSummary(leadMinutes, result, error) {
  if (error) return `上课提醒未能设置：${error && error.message ? error.message : error}`;
  if (!result) return "";
  if (!leadMinutes) return "上课提醒：已关闭";
  return `上课提醒：提前 ${leadMinutes} 分钟，已安排 ${result.scheduled} 条`;
}

/** 桌面小组件进程。widgetFamily 有值就一定是小组件，避免只看 runsInWidget 漏判。 */
function inWidget() {
  return Boolean(config.runsInWidget || config.widgetFamily);
}

// ======================================================================
// 在 Scriptable 里直接运行：预览 / 刷新 / 更新 / 打开网站
// ======================================================================

async function updateScript() {
  const req = new Request(WIDGET_URL.replace(/\.json$/, ".js"));
  req.timeoutInterval = 15;
  const code = await req.loadString();
  const status = req.response && req.response.statusCode;
  if (status !== 200 || !/const SCRIPT_VERSION = "sha-[0-9a-f]+"/.test(code) || !code.includes(WIDGET_URL)) {
    throw new Error(status === 404 ? "链接已失效，请到网站重新复制脚本" : `下载失败（${status || "网络错误"}）`);
  }
  const version = (code.match(/const SCRIPT_VERSION = "([^"]+)"/) || [])[1] || "?";
  // 脚本可能放在 iCloud 里；没开 iCloud 时 FileManager.iCloud() 会抛错
  let fm = FileManager.local();
  try {
    const icloud = FileManager.iCloud();
    if (icloud.isFileStoredIniCloud(module.filename)) fm = icloud;
  } catch (_) {
    // 用本地
  }
  // 服务器下发的新版本不含代抓密钥（只凭链接拿不到），把手里的带过去
  fm.writeString(module.filename, hasFetchKey() ? code.replace(/const FETCH_KEY = "[^"]*"/, `const FETCH_KEY = "${FETCH_KEY}"`) : code);
  return version;
}

async function say(title, message) {
  const a = new Alert();
  a.title = title;
  a.message = message;
  a.addAction("好");
  await a.present();
}

async function refreshNow() {
  const got = await readFeed(refreshUrl(WIDGET_URL));
  if (got.error) throw new Error(got.error);
  const delegated = Boolean(got.data.fetch);
  got.data = await withDelegation(got.data);
  writeJsonFile(CACHE_FILE(), got.data);
  const refresh = got.data.refresh || {};
  if (needsLogin(got.data)) {
    await say("需要重新登录", "自动刷新已暂停。打开网站登录一次后，小组件才能继续更新。");
  } else if (got.data.status === "error") {
    await say("刷新失败", "这次没能从学校拿到课表，服务器稍后会自动重试。");
  } else if (delegated && !refresh.pending) {
    await say("已更新", "这台手机刚从学校拿到了最新课表。");
  } else if (refresh.pending) {
    await say("已安排刷新", "正在向学校拉取课表，小组件大约两分钟后会换成新的。");
  } else if (refresh.fresh) {
    await say("刚刚更新过", "两分钟内刚同步过，先用现在的课表。");
  } else {
    await say("没能刷新", "服务器没有安排刷新，稍后再试。");
  }
}

/** 菜单 → 订阅到日历：向服务器要 ICS 订阅链接，用 webcal:// 打开，iOS 弹出“订阅”确认。 */
async function subscribeCalendar() {
  const req = new Request(calendarUrl(WIDGET_URL));
  req.method = "POST";
  req.timeoutInterval = 15;
  let body = null;
  try {
    body = await req.loadJSON();
  } catch (_) {
    throw new Error("网络错误，稍后再试");
  }
  const status = req.response && req.response.statusCode;
  if (status === 404) throw new Error("链接已失效，请到网站重新复制脚本");
  if (status !== 200 || !body || !/^https?:\/\/\S+\.ics$/.test(String(body.ics_url || ""))) {
    throw new Error(`没拿到订阅链接（${status || "网络错误"}）`);
  }
  const confirm = new Alert();
  confirm.title = "订阅到日历";
  confirm.message = "接下来系统会询问是否订阅，点“订阅”→“添加”。\n"
    + "订阅后课表会出现在“日历”App 里并自动更新；不要的话在日历 App 里删掉这个订阅即可。\n"
    + "已经订阅过就不用再订，否则会出现两份。";
  confirm.addAction("去订阅");
  confirm.addCancelAction("取消");
  if ((await confirm.present()) !== 0) return;
  Safari.open(webcalUrl(body.ics_url));
}

const LEAD_CHOICES = [0, 5, 10, 15, 20, 30, 45, 60];

/** 菜单 → 提醒时间：选好记到本机，马上按新的分钟数重排。 */
async function chooseLead(result, current, fromParam) {
  const sheet = new Alert();
  sheet.title = "提前多久提醒上课";
  sheet.message = fromParam
    ? `小组件 Parameter 里写了 ${current}，以 Parameter 为准；要改请编辑小组件。`
    : `现在：${current ? `提前 ${current} 分钟` : "已关闭"}。桌面小组件的 Parameter 里写了数字的话，以 Parameter 为准。`;
  for (const n of LEAD_CHOICES) sheet.addAction(n ? `提前 ${n} 分钟${n === current ? "（当前）" : ""}` : `关闭提醒${current === 0 ? "（当前）" : ""}`);
  sheet.addCancelAction("取消");
  const index = await sheet.presentSheet();
  if (index < 0 || index >= LEAD_CHOICES.length) return;
  const lead = LEAD_CHOICES[index];
  updateState({ want: lead });
  const synced = await syncReminders(result.data, shanghaiNow(), lead, siteUrl());
  await say("已设置", remindSummary(lead, synced));
}

async function inAppMenu(result, mode, remindNote, lead, fromParam, smallList) {
  const alert = new Alert();
  alert.title = "南财课表小组件";
  const latest = result.data && result.data.script_version;
  const versionNote = `脚本版本 ${SCRIPT_VERSION}${isOutdated(latest, SCRIPT_VERSION) ? `，可更新到 ${latest}` : ""}`;
  const keyNote = result.data && needsFetchKey(result.data)
    ? "这个脚本不能用手机直接向学校获取课表，现在由服务器拉取。要恢复，请到网站设置重新复制脚本并替换。" : "";
  alert.message = [versionNote, keyNote, remindNote].filter(Boolean).join("\n");
  const preview = (family, m) => buildWidget(result.data, { family, mode: m, offline: result.offline, smallList });
  const actions = [
    ["预览今天（中号）", () => preview("medium", "today").presentMedium()],
    ["预览明天（中号）", () => preview("medium", "tomorrow").presentMedium()],
    ["预览本周（大号）", () => preview("large", "week").presentLarge()],
    ["预览铺满（大号）", () => preview("large", "full").presentLarge()],
    ["预览小号", () => preview("small", mode).presentSmall()],
    ["提醒时间", () => chooseLead(result, lead, fromParam)],
    ["刷新课表", refreshNow],
    ["订阅到日历", subscribeCalendar],
    ["更新脚本", async () => {
      const version = await updateScript();
      await say("已更新", `脚本已更新到 ${version}，小组件下次刷新时生效。`);
    }],
    ["打开网站", () => Safari.open(siteUrl())],
  ];
  if (result.error) actions.splice(0, actions.findIndex(([label]) => label === "预览小号") + 1);
  if (!result.data) actions.splice(actions.findIndex(([label]) => label === "提醒时间"), 1);
  for (const [label] of actions) alert.addAction(label);
  alert.addCancelAction("取消");
  const index = await alert.presentSheet();
  if (index >= 0 && actions[index]) await actions[index][1]();
}

async function main() {
  const family = config.widgetFamily || "medium";
  const param = parseParam(args.widgetParameter, family);
  if (!/^https?:\/\//.test(WIDGET_URL)) {
    const widget = errorWidget("请从网站「设置 → 桌面小组件」复制脚本，里面会带上你的专属链接");
    if (inWidget()) Script.setWidget(widget);
    else await widget.presentMedium();
    return;
  }
  const result = await load();
  const state = readState();
  const lead = remindLead(param.remindMinutes, state);
  // 先把小组件交出去再结束。桌面进程里调用 Notification 经常不返回，
  // 系统会杀掉脚本，桌面就留下 “Call Script.setWidget()”。
  if (inWidget()) {
    // 提醒要到 Scriptable 里运行脚本时才排，那时拿不到 Parameter：把这里写的分钟数记到本机
    if (validLead(param.remindMinutes) && (!state || state.want !== param.remindMinutes)) {
      updateState({ want: param.remindMinutes });
    }
    const resync = needsReminderResync(result.data, state, lead);
    Script.setWidget(result.error ? errorWidget(result.error)
      : buildWidget(result.data, { family, mode: param.mode, offline: result.offline, resync, smallList: param.smallList }));
    return;
  }
  let remindNote = "";
  if (result.data) {
    try {
      const synced = await syncReminders(result.data, shanghaiNow(), lead, siteUrl());
      remindNote = remindSummary(lead, synced);
    } catch (e) {
      remindNote = remindSummary(lead, null, e);
    }
  }
  try {
    await inAppMenu(result, param.mode, remindNote, lead, validLead(param.remindMinutes), param.smallList);
  } catch (e) {
    await say("出错了", String(e && e.message ? e.message : e));
  }
}

if (typeof ListWidget === "undefined") {
  // Node 测试：只导出纯逻辑
  globalThis.__nufeWidget = {
    SCRIPT_VERSION, parseMode, parseParam, remindLead, shanghaiNow, lessonDate, daysBetween, isOutdated, cacheName, siteLink,
    resolveDays, annotate, cancelledOn, termState, buildPlan, weekToShow, weekColumns, widgetSizeFor, unitRange, gridLayout, textWidth, lineHeight, chipNeed, fitRoom, splitRoom, linesNeeded, chipPlan, showsChanges, planHasChanges,
    needsReminderResync, headerNote, nextRefreshMs, lessonDays, refreshUrl, reminderPlan, reminderDiff, examInfo,
    uploadUrl, calendarUrl, webcalUrl, isLoginUrl, jwxtUrl, resolveLocation, delegatedFetch,
  };
} else {
  main().catch((e) => {
    if (inWidget()) {
      try { Script.setWidget(errorWidget(`出错了：${e && e.message ? e.message : e}`)); } catch (_) { /* 已经在收尾 */ }
    }
  }).finally(() => Script.complete());
}
