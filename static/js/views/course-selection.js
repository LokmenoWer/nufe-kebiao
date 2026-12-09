import { api, getCsrfToken, withQuery } from "../api.js";
import { h, replace } from "../dom.js";
import { icon } from "../icons.js";
import { openDialog, confirmDialog } from "../components/dialog.js";
import { showToast } from "../components/toast.js";
import { createVpnShortcut } from "../components/vpn-shortcut.js";
import * as T from "../time.js";

const STATUS = {
  scheduled: ["待到点执行", "scheduled"],
  running: ["正在抢课", "running"],
  success: ["选课成功", "success"],
  failed: ["需要处理", "failed"],
  cancelled: ["已取消", "cancelled"],
};
const EVENT_STAGE = { submit: "提交", poll: "查询", result: "结果", reconcile: "课表对账", schedule: "调度", internal: "内部错误" };
const EVENT_STATUS = {
  started: "发起", accepted: "已受理", resume: "续查", success: "成功",
  retryable: "等待重试", rejected: "未选中", retry: "自动重试", failed: "失败",
};

function planStatus(plan) {
  if (plan.status === "scheduled" && plan.next_attempt_at) return ["持续重试中", "retrying"];
  return STATUS[plan.status] || [plan.status, "scheduled"];
}

function metric(label, value, tone = "") {
  return h("div", { class: `selection-metric ${tone}` },
    h("span", {}, label), h("strong", {}, value));
}

export function openCourseSelection({ onOpenSettings } = {}) {
  let destroyed = false;
  let pollTimer = 0;
  let turns = [];
  let plans = [];
  let currentTurn = null;
  let catalog = null;
  let chosen = [];
  let loading = false;
  let saving = false;

  const planHost = h("div", { class: "selection-plans" });
  const message = h("p", { class: "form-error selection-message", role: "status" });
  const planTabCount = h("span", { class: "selection-tab-count", hidden: true });
  const assistantTabDot = h("span", { class: "selection-assistant-dot" });
  const mainView = h("div", { class: "selection-main-view" });
  const assistantView = h("div", { class: "selection-assistant-view", hidden: true });
  const planTab = h("button", { type: "button", class: "selection-tab is-active", role: "tab", "aria-selected": "true" },
    icon("layers"), "抢课计划", planTabCount);
  const assistantTab = h("button", { type: "button", class: "selection-tab", role: "tab", "aria-selected": "false" },
    icon("sparkles"), "本地助手", assistantTabDot);

  const turnSelect = h("select", {
    id: "course-selection-turn", class: "select selection-turn-select", "aria-label": "选课批次",
    onChange: () => selectTurn(Number(turnSelect.value)),
  });
  const refreshBtn = h("button", { type: "button", class: "btn btn-sm selection-refresh", onClick: () => loadTurns(true) },
    icon("refresh"), "刷新");
  const turnMeta = h("div", { class: "selection-turn-meta", hidden: true });
  const setupTitle = h("h3", {}, "创建抢课计划");
  const search = h("input", {
    type: "search", placeholder: "搜索课程、教师、上课时间或课程代码",
    "aria-label": "搜索可选教学班", onInput: () => renderLessons(),
  });
  const lessonCount = h("span", { class: "selection-section-count" });
  const lessonHost = h("div", { class: "selection-lessons" });
  const chosenCount = h("span", { class: "selection-section-count" }, "0 / 10");
  const chosenHost = h("div", { class: "selection-chosen" });
  const saveBtn = h("button", { type: "button", class: "btn btn-primary", onClick: () => save() },
    icon("sparkles"), "启动持续抢课");
  const saveBar = h("div", { class: "selection-save-bar" },
    h("p", { class: "hint" }, "按志愿顺序尝试，未选中会持续重试直到成功或批次结束。"), saveBtn);
  const editor = h("div", { class: "selection-editor", hidden: true },
    h("div", { class: "selection-search" }, icon("search"), search),
    h("div", { class: "selection-columns" },
      h("section", { class: "selection-browser" },
        h("div", { class: "selection-section-head" },
          h("div", {}, h("span", { class: "selection-step" }, "02"), h("h3", {}, "选择教学班")), lessonCount),
        lessonHost),
      h("section", { class: "selection-priority" },
        h("div", { class: "selection-section-head" },
          h("div", {}, h("span", { class: "selection-step" }, "03"), h("h3", {}, "排定志愿")), chosenCount),
        h("p", { class: "hint selection-priority-hint" }, "优先尝试第一志愿，可调整顺序，最多 10 项。"),
        chosenHost,
        saveBar)));
  const setup = h("section", { class: "selection-setup" },
    h("div", { class: "selection-setup-head" },
      h("div", {}, h("span", { class: "selection-eyebrow" }, "NEW PLAN"), setupTitle),
      h("span", { class: "selection-setup-note" }, "01 选择批次")),
    h("div", { class: "selection-turn-row" },
      h("div", { class: "selection-turn-field" }, h("label", { for: turnSelect.id }, "选课批次"), turnSelect),
      refreshBtn),
    turnMeta,
    message,
    editor);

  const assistantPlatform = h("select", { class: "select", "aria-label": "本地助手系统" },
    h("option", { value: "windows-amd64" }, "Windows 64 位"),
    h("option", { value: "macos-arm64" }, "macOS · Apple 芯片"),
    h("option", { value: "macos-amd64" }, "macOS · Intel"),
    h("option", { value: "linux-amd64" }, "Linux · x86_64"),
    h("option", { value: "linux-arm64" }, "Linux · ARM64"));
  const assistantStatus = h("span", { class: "selection-assistant-status" }, "正在读取状态…");
  const assistantDownload = h("button", { type: "button", class: "btn btn-primary" }, icon("arrow-down"), "下载个人配对包");
  const assistantRevoke = h("button", { type: "button", class: "btn btn-sm btn-ghost", hidden: true }, "解绑并作废配置");
  const assistant = h("section", { class: "selection-assistant" },
    h("div", { class: "selection-assistant-hero" },
      h("div", { class: "selection-assistant-icon" }, icon("sparkles")),
      h("div", {},
        h("span", { class: "selection-eyebrow" }, "LOCAL WORKER"),
        h("h3", {}, "在你的电脑上，全速抢课"),
        h("p", { class: "hint" }, "免安装、免运行库，本机直连学校。与服务器自动互斥，断线后无缝接管。")),
      assistantStatus),
    h("div", { class: "selection-assistant-features" },
      h("div", {}, h("strong", {}, "6 并发"), h("span", {}, "独立高速限流")),
      h("div", {}, h("strong", {}, "断点续查"), h("span", {}, "保留学校请求编号")),
      h("div", {}, h("strong", {}, "自动接管"), h("span", {}, "离线约 45 秒恢复"))),
    h("div", { class: "selection-assistant-download" },
      h("div", { class: "selection-assistant-form" },
        h("label", { class: "field" }, h("span", { class: "field-label" }, "选择运行系统"), assistantPlatform),
        assistantDownload),
      h("p", { class: "hint" }, "每次下载都会作废旧配置。压缩包包含程序、个人配置与中文说明，请勿分享。"),
      assistantRevoke),
    h("ol", { class: "selection-assistant-steps" },
      h("li", {}, h("span", {}, "1"), h("div", {}, h("strong", {}, "下载并完整解压"), h("p", { class: "hint" }, "程序与 JSON 配置必须留在同一目录。"))),
      h("li", {}, h("span", {}, "2"), h("div", {}, h("strong", {}, "运行助手"), h("p", { class: "hint" }, "Windows 运行 exe；macOS / Linux 运行“启动助手.command”。"))),
      h("li", {}, h("span", {}, "3"), h("div", {}, h("strong", {}, "保持窗口运行"), h("p", { class: "hint" }, "选中后可关闭；停止助手不影响服务器继续执行。")))));

  const vpnShortcut = createVpnShortcut({
    onOpenSettings: () => onOpenSettings?.("vpn"),
    onChanged: () => loadTurns(),
  });
  assistantView.append(assistant, h("section", { class: "selection-network" },
    h("div", { class: "selection-section-head" }, h("div", {}, h("span", { class: "selection-step" }, "VPN"), h("h3", {}, "网络通道"))),
    vpnShortcut.el));
  mainView.append(planHost, setup);

  const content = h("div", { class: "selection-body" },
    h("header", { class: "selection-head" },
      h("div", { class: "selection-head-copy" },
        h("span", { class: "selection-eyebrow" }, "COURSE ASSIST"),
        h("h2", {}, "自动抢课"),
        h("p", {}, "到点提交，持续重试，直到把课程收入课表。")),
      h("div", { class: "selection-head-actions" },
        h("span", { class: "selection-speed" }, h("i", {}), "6 并发 · 持续执行"),
        h("button", { type: "button", class: "btn btn-icon btn-ghost selection-close", "aria-label": "关闭", onClick: () => dialog.close() }, icon("x")))),
    h("nav", { class: "selection-tabs", role: "tablist", "aria-label": "抢课功能" }, planTab, assistantTab),
    mainView,
    assistantView);
  const dialog = openDialog({
    className: "modal selection-dialog", label: "自动抢课", content,
    onClose: () => {
      destroyed = true;
      window.clearTimeout(pollTimer);
      vpnShortcut.destroy();
    },
  });

  function setView(name) {
    const assistantActive = name === "assistant";
    mainView.hidden = assistantActive;
    assistantView.hidden = !assistantActive;
    for (const [button, active] of [[planTab, !assistantActive], [assistantTab, assistantActive]]) {
      button.classList.toggle("is-active", active);
      button.setAttribute("aria-selected", String(active));
    }
    if (assistantActive) loadAssistantStatus();
  }
  planTab.addEventListener("click", () => setView("plans"));
  assistantTab.addEventListener("click", () => setView("assistant"));

  const agent = navigator.userAgent.toLowerCase();
  if (agent.includes("windows")) assistantPlatform.value = "windows-amd64";
  else if (agent.includes("mac")) assistantPlatform.value = "macos-arm64";
  else if (agent.includes("linux") && !agent.includes("android")) assistantPlatform.value = "linux-amd64";

  async function loadAssistantStatus() {
    try {
      const data = await api.get("api/course-selection/assistant");
      if (destroyed) return;
      assistantRevoke.hidden = !data.enabled;
      assistantTabDot.classList.toggle("is-online", Boolean(data.last_seen_at && Date.now() / 1000 - data.last_seen_at < 45));
      assistantStatus.className = `selection-assistant-status ${data.enabled ? "is-paired" : ""}`;
      assistantStatus.textContent = data.enabled
        ? data.last_seen_at ? `最近在线 ${T.formatDateTime(data.last_seen_at)}` : "已配对 · 等待启动"
        : "未配对";
    } catch (error) {
      if (!destroyed) assistantStatus.textContent = error.message;
    }
  }

  assistantDownload.addEventListener("click", async () => {
    const platform = assistantPlatform.value;
    assistantDownload.disabled = true;
    assistantDownload.textContent = "正在生成配对包…";
    try {
      const response = await fetch(`api/course-selection/assistant/package/${platform}`, {
        method: "POST", headers: { "X-CSRF-Token": getCsrfToken() || "" }, credentials: "same-origin",
      });
      if (!response.ok) {
        const body = await response.json().catch(() => null);
        throw new Error(body?.detail || "配对包生成失败，请稍后重试");
      }
      const url = URL.createObjectURL(await response.blob());
      const link = h("a", { href: url, download: `nufe-selection-helper-${platform}.zip` });
      document.body.append(link);
      link.click();
      link.remove();
      window.setTimeout(() => URL.revokeObjectURL(url), 1000);
      showToast("配对包已下载，完整解压后运行即可", { type: "success" });
      await loadAssistantStatus();
    } catch (error) {
      showToast(error.message, { type: "error" });
    } finally {
      assistantDownload.disabled = false;
      replace(assistantDownload, icon("arrow-down"), "下载个人配对包");
    }
  });

  assistantRevoke.addEventListener("click", async () => {
    if (!await confirmDialog({ title: "解绑本地助手？", message: "已下载的配对配置会立即失效，服务器仍会继续执行抢课计划。", confirmText: "解绑" })) return;
    try {
      await api.post("api/course-selection/assistant/revoke");
      await loadAssistantStatus();
      showToast("本地助手已解绑", { type: "success" });
    } catch (error) {
      showToast(error.message, { type: "error" });
    }
  });

  function planForTurn(turnId) {
    return plans.find((p) => p.turn_id === turnId && p.status !== "cancelled") || null;
  }

  function schedulePoll() {
    window.clearTimeout(pollTimer);
    const now = Date.now() / 1000;
    if (plans.some((p) => p.status === "running" ||
      (p.status === "scheduled" && p.next_attempt_at && p.end_at >= now))) {
      pollTimer = window.setTimeout(() => loadPlans(), 1500);
    }
  }

  async function loadPlans() {
    try {
      const data = await api.get("api/course-selection/plans");
      if (destroyed) return;
      plans = data.plans || [];
      renderPlans();
      schedulePoll();
    } catch (error) {
      if (!destroyed) message.textContent = error.message;
    }
  }

  function runPlan(plan) {
    return async () => {
      const first = plan.lessons?.[0];
      const ok = await confirmDialog({
        title: "立即开始持续抢课？",
        message: `将从第一志愿“${first?.name || "未设置"}”开始，未选中会持续重试直到成功或批次结束。`,
        confirmText: "开始抢课",
      });
      if (!ok) return;
      try {
        const result = await api.post(`api/course-selection/plans/${plan.id}/run`);
        plans = plans.map((p) => p.id === plan.id ? result : p);
        renderPlans();
        schedulePoll();
        showToast("已开始持续提交选课请求", { type: "success" });
      } catch (error) {
        showToast(error.message, { type: "error" });
      }
    };
  }

  function renderPlans() {
    const openEvents = new Set([...planHost.querySelectorAll("details[open]")].map((node) => node.dataset.planId));
    const visible = plans.filter((p) => p.status !== "cancelled");
    const active = visible.filter((p) => ["scheduled", "running"].includes(p.status)).length;
    planTabCount.hidden = !active;
    planTabCount.textContent = active ? String(active) : "";
    setupTitle.textContent = visible.length ? "创建或调整计划" : "创建抢课计划";
    if (!visible.length) {
      replace(planHost);
      return;
    }
    replace(planHost, ...visible.map((plan) => {
      const now = Date.now() / 1000;
      const [status, tone] = planStatus(plan);
      const canRun = ["scheduled", "failed"].includes(plan.status) && plan.start_at <= now && now <= plan.end_at;
      const events = [...(plan.events || [])].reverse();
      const runBtn = h("button", {
        type: "button", class: "btn btn-sm", disabled: !canRun,
        title: canRun ? "立即按志愿顺序提交" : "到选课开放时间后可手动执行",
        onClick: () => runPlan(plan)(),
      }, icon("sparkles"), plan.status === "failed" ? "重试" : "立即抢课");
      const cancelBtn = h("button", {
        type: "button", class: "btn btn-sm btn-ghost",
        onClick: async () => {
          if (!await confirmDialog({ title: "取消这个抢课计划？", message: plan.turn_name, confirmText: "取消计划", danger: true })) return;
          try {
            await api.post(`api/course-selection/plans/${plan.id}/cancel`);
            plans = plans.filter((p) => p.id !== plan.id);
            renderPlans();
            if (currentTurn?.id === plan.turn_id) chosen = [];
            renderChosen();
          } catch (error) {
            showToast(error.message, { type: "error" });
          }
        },
      }, "取消计划");
      return h("article", { class: `selection-plan is-${tone}` },
        h("div", { class: "selection-plan-band" },
          h("span", { class: "selection-plan-status" }, h("i", {}), status),
          h("span", { class: "selection-plan-attempts" }, `第 ${plan.attempts || 0} 轮执行`)),
        h("div", { class: "selection-plan-content" },
          h("div", { class: "selection-plan-title" },
            h("div", {}, h("span", { class: "selection-eyebrow" }, `TURN ${plan.turn_id}`), h("h3", {}, plan.turn_name || `批次 ${plan.turn_id}`)),
            ["scheduled", "failed"].includes(plan.status) ? h("div", { class: "button-row" }, runBtn, cancelBtn) : null),
          h("div", { class: "selection-metrics" },
            metric("开放时间", T.formatDateTime(plan.start_at)),
            metric("下一次执行", plan.next_attempt_at ? T.formatDateTime(plan.next_attempt_at) : plan.status === "running" ? "正在进行" : "等待调度", plan.next_attempt_at ? "is-accent" : ""),
            metric("已选课程", plan.result_text || "尚未选中", plan.result_text ? "is-success" : "")),
          h("ol", { class: "selection-plan-lessons" },
            ...(plan.lessons || []).map((lesson, index) => h("li", {
              class: lesson.id === plan.selected_lesson_id ? "is-selected" : "",
            }, h("span", {}, index + 1), h("strong", {}, lesson.name), lesson.id === plan.selected_lesson_id ? icon("check") : null))),
          plan.last_error ? h("div", { class: `selection-feedback ${plan.status === "failed" ? "is-error" : ""}` },
            icon(plan.status === "failed" ? "alert" : "info"),
            h("div", {}, h("strong", {}, "最新学校反馈"), h("p", {}, plan.last_error))) : null,
          events.length ? h("details", {
            class: "selection-events", dataset: { planId: plan.id }, open: openEvents.has(String(plan.id)),
          },
            h("summary", {}, h("span", {}, icon("list"), `执行时间线 · ${events.length} 条`),
              events[0].message ? h("span", { class: "selection-events-latest" }, events[0].message) : null),
            h("ol", {}, ...events.map((event) => h("li", {},
              h("i", {}),
              h("div", { class: "selection-event-body" },
                h("div", { class: "selection-event-meta" },
                  h("strong", {}, EVENT_STAGE[event.stage] || event.stage),
                  h("span", {}, EVENT_STATUS[event.status] || event.status),
                  h("time", {}, T.formatDateTime(event.time))),
                event.message ? h("p", {}, event.message) : null,
                event.request_id ? h("code", { title: "学校选课请求编号" }, `请求 ${event.request_id}`) : null))))) : null));
    }));
  }

  async function loadTurns(manual = false) {
    if (loading) return;
    loading = true;
    message.textContent = "";
    refreshBtn.disabled = true;
    refreshBtn.classList.add("is-spinning");
    try {
      const data = await api.get("api/course-selection/turns");
      if (destroyed) return;
      turns = data.turns || [];
      plans = data.plans || plans;
      renderTurns();
      renderPlans();
      if (manual) showToast("选课批次已刷新", { type: "success" });
    } catch (error) {
      if (!destroyed) message.textContent = error.message;
    } finally {
      loading = false;
      refreshBtn.disabled = false;
      refreshBtn.classList.remove("is-spinning");
    }
  }

  function renderTurns() {
    const previous = currentTurn?.id;
    replace(turnSelect,
      h("option", { value: "" }, turns.length ? "请选择选课批次" : "当前没有可见选课批次"),
      ...turns.map((turn) => h("option", { value: turn.id }, turn.name)));
    turnSelect.disabled = !turns.length;
    if (previous && turns.some((turn) => turn.id === previous)) {
      turnSelect.value = String(previous);
      selectTurn(previous);
      return;
    }
    editor.hidden = true;
    currentTurn = null;
    catalog = null;
    turnMeta.hidden = false;
    replace(turnMeta, h("p", { class: "hint" }, turns.length
      ? "批次开放状态与课程以学校实时返回为准。"
      : "学校尚未发布当前账号可进入的批次，可稍后刷新。"));
  }

  async function selectTurn(turnId) {
    currentTurn = turns.find((turn) => turn.id === turnId) || null;
    catalog = null;
    chosen = [];
    editor.hidden = !currentTurn;
    if (!currentTurn) {
      turnMeta.hidden = true;
      return;
    }
    const plan = planForTurn(currentTurn.id);
    chosen = plan && ["scheduled", "failed", "running"].includes(plan.status) ? (plan.lessons || []).map((x) => x.id) : [];
    turnMeta.hidden = false;
    replace(turnMeta,
      h("div", { class: "selection-turn-time" }, icon("clock"),
        h("span", {}, currentTurn.start_text || T.formatDateTime(currentTurn.start_at))),
      h("div", { class: "selection-turn-rules" }, ...(currentTurn.rules || []).map((rule) => h("span", {}, rule))));
    lessonHost.textContent = "正在读取可选教学班…";
    renderChosen();
    saveBar.hidden = Boolean(plan && ["running", "success"].includes(plan.status));
    try {
      const data = await api.get(withQuery(`api/course-selection/turns/${currentTurn.id}/lessons`, {
        student_id: currentTurn.student_id,
      }));
      if (destroyed || currentTurn?.id !== turnId) return;
      catalog = data;
      renderLessons();
      renderChosen();
      message.textContent = data.truncated ? "课程较多，目前只显示前 500 个教学班，请使用搜索缩小范围。" : "";
    } catch (error) {
      if (!destroyed) message.textContent = error.message;
      lessonHost.textContent = "读取失败，请重新选择批次重试。";
    }
  }

  function renderLessons() {
    if (!catalog) return;
    const query = search.value.trim().toLowerCase();
    const filtered = catalog.lessons.filter((lesson) => !query || [
      lesson.name, lesson.course_name, lesson.code, lesson.time, ...(lesson.teachers || []),
    ].join(" ").toLowerCase().includes(query));
    lessonCount.textContent = `${filtered.length} 个教学班`;
    if (!filtered.length) {
      replace(lessonHost, h("div", { class: "selection-empty" }, icon("search"), h("strong", {}, "没有匹配的教学班"), h("p", { class: "hint" }, "试试课程名、教师或上课时间。")));
      return;
    }
    replace(lessonHost, ...filtered.map((lesson) => {
      const index = chosen.indexOf(lesson.id);
      const added = index >= 0;
      const addBtn = h("button", {
        type: "button", class: `btn btn-sm ${added ? "btn-ghost" : ""}`, disabled: lesson.selected || added || chosen.length >= 10,
        onClick: () => {
          if (!chosen.includes(lesson.id) && chosen.length < 10) chosen.push(lesson.id);
          renderLessons();
          renderChosen();
        },
      }, lesson.selected ? "教务已选" : added ? `第 ${index + 1} 志愿` : "+ 加入");
      return h("article", { class: `selection-lesson ${added ? "is-added" : ""}` },
        h("div", { class: "selection-lesson-main" },
          h("div", { class: "selection-lesson-title" }, h("strong", {}, lesson.name), h("span", { class: "selection-code" }, lesson.code)),
          h("span", { class: "selection-course-name" }, lesson.course_name),
          h("div", { class: "selection-lesson-meta" },
            h("span", {}, (lesson.teachers || []).join("、") || "教师待定"),
            h("span", {}, lesson.time || "时间待定"),
            h("span", {}, `${lesson.campus || "校区待定"}${lesson.limit_count != null ? ` · 容量 ${lesson.limit_count}` : ""}`))),
        addBtn);
    }));
  }

  function renderChosen() {
    const byId = new Map((catalog?.lessons || plans.find((p) => p.turn_id === currentTurn?.id)?.lessons || [])
      .map((lesson) => [lesson.id, lesson]));
    chosen = chosen.filter((id) => byId.has(id) || !catalog);
    chosenCount.textContent = `${chosen.length} / 10`;
    if (!chosen.length) {
      replace(chosenHost, h("div", { class: "selection-empty selection-chosen-empty" },
        icon("layers"), h("strong", {}, "志愿列表还是空的"), h("p", { class: "hint" }, "从左侧加入课程，第一志愿优先。")));
    } else {
      replace(chosenHost, ...chosen.map((id, index) => {
        const lesson = byId.get(id) || { name: `教学班 ${id}` };
        const move = (delta) => {
          const target = index + delta;
          if (target < 0 || target >= chosen.length) return;
          [chosen[index], chosen[target]] = [chosen[target], chosen[index]];
          renderLessons();
          renderChosen();
        };
        return h("div", { class: "selection-choice" },
          h("span", { class: "selection-rank" }, index + 1),
          h("div", { class: "selection-choice-name" }, h("strong", {}, lesson.name), h("span", { class: "hint" }, lesson.time || "时间待定")),
          h("div", { class: "selection-choice-actions" },
            h("button", { type: "button", class: "btn btn-icon btn-sm btn-ghost", "aria-label": "上移", disabled: index === 0, onClick: () => move(-1) }, "↑"),
            h("button", { type: "button", class: "btn btn-icon btn-sm btn-ghost", "aria-label": "下移", disabled: index === chosen.length - 1, onClick: () => move(1) }, "↓"),
            h("button", {
              type: "button", class: "btn btn-icon btn-sm btn-ghost", "aria-label": "移除",
              onClick: () => {
                chosen = chosen.filter((x) => x !== id);
                renderLessons();
                renderChosen();
              },
            }, icon("x"))));
      }));
    }
    saveBtn.disabled = saving || !chosen.length;
  }

  async function save() {
    if (!currentTurn || !chosen.length || saving) return;
    saving = true;
    saveBtn.disabled = true;
    saveBtn.textContent = "正在验证志愿…";
    try {
      const plan = await api.request("api/course-selection/plans", {
        method: "PUT",
        body: { student_id: currentTurn.student_id, turn_id: currentTurn.id, lesson_ids: chosen },
      });
      plans = [...plans.filter((p) => p.id !== plan.id), plan];
      renderPlans();
      saveBar.hidden = false;
      setView("plans");
      planHost.scrollIntoView({ behavior: "smooth", block: "start" });
      showToast(`计划已启用，将在 ${T.formatDateTime(plan.start_at)} 开始持续抢课`, { type: "success" });
    } catch (error) {
      showToast(error.message, { type: "error" });
    } finally {
      saving = false;
      replace(saveBtn, icon("sparkles"), "启动持续抢课");
      renderChosen();
    }
  }

  renderTurns();
  loadAssistantStatus();
  loadPlans();
  loadTurns();
}
