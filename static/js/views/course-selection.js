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
    "抢课", planTabCount);
  const assistantTab = h("button", { type: "button", class: "selection-tab", role: "tab", "aria-selected": "false" },
    "本地助手", assistantTabDot);

  const turnSelect = h("select", {
    id: "course-selection-turn", class: "select selection-turn-select", "aria-label": "选课批次",
    onChange: () => selectTurn(Number(turnSelect.value)),
  });
  const refreshBtn = h("button", { type: "button", class: "btn btn-sm selection-refresh", onClick: () => loadTurns(true) },
    icon("refresh"), "刷新");
  const turnMeta = h("div", { class: "selection-turn-meta", hidden: true });
  const setupTitle = h("h3", {}, "添加志愿");
  const search = h("input", {
    type: "search", placeholder: "搜索课程、教师或时间",
    "aria-label": "搜索可选教学班", onInput: () => renderLessons(),
  });
  const lessonCount = h("span", { class: "selection-section-count" });
  const lessonHost = h("div", { class: "selection-lessons" });
  const chosenCount = h("span", { class: "selection-section-count" }, "0 / 10");
  const chosenHost = h("div", { class: "selection-chosen" });
  const saveBtn = h("button", { type: "button", class: "btn btn-primary", onClick: () => save() }, "保存并抢课");
  const saveBar = h("div", { class: "selection-save-bar" }, saveBtn);
  const editor = h("div", { class: "selection-editor", hidden: true },
    h("div", { class: "selection-search" }, icon("search"), search),
    h("div", { class: "selection-columns" },
      h("section", { class: "selection-browser" },
        h("div", { class: "selection-section-head" }, h("h3", {}, "可选课程"), lessonCount),
        lessonHost),
      h("section", { class: "selection-priority" },
        h("div", { class: "selection-section-head" }, h("h3", {}, "志愿顺序"), chosenCount),
        chosenHost,
        saveBar)));
  const setup = h("section", { class: "selection-setup" },
    h("div", { class: "selection-setup-head" }, setupTitle),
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
  const assistantStatus = h("span", { class: "selection-assistant-status" }, "未配对");
  const assistantDownload = h("button", { type: "button", class: "btn btn-primary" }, icon("arrow-down"), "下载助手");
  const assistantRevoke = h("button", { type: "button", class: "btn btn-sm btn-ghost", hidden: true }, "解绑");
  const assistant = h("section", { class: "selection-assistant" },
    h("div", { class: "selection-assistant-head" }, h("h3", {}, "本地助手"), assistantStatus),
    h("div", { class: "selection-assistant-download" },
      h("div", { class: "selection-assistant-form" },
        h("label", { class: "field" }, h("span", { class: "field-label" }, "系统"), assistantPlatform),
        assistantDownload),
      h("p", { class: "hint" }, "解压后运行，保持窗口开启。配置文件请勿分享。"),
      assistantRevoke));

  const vpnShortcut = createVpnShortcut({
    onOpenSettings: () => onOpenSettings?.("vpn"),
    onChanged: () => loadTurns(),
  });
  assistantView.append(assistant, h("section", { class: "selection-network" },
    h("div", { class: "selection-section-head" }, h("h3", {}, "VPN")), vpnShortcut.el));
  mainView.append(planHost, setup);

  const content = h("div", { class: "selection-body" },
    h("header", { class: "selection-head" },
      h("h2", {}, "自动抢课"),
      h("button", { type: "button", class: "btn btn-icon btn-ghost selection-close", "aria-label": "关闭", onClick: () => dialog.close() }, icon("x"))),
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
      const online = Boolean(data.last_seen_at && Date.now() / 1000 - data.last_seen_at < 45);
      assistantRevoke.hidden = !data.enabled;
      assistantTabDot.classList.toggle("is-online", online);
      assistantStatus.className = `selection-assistant-status ${online ? "is-online" : ""}`;
      assistantStatus.textContent = online ? "运行中" : data.enabled ? "已配对" : "未配对";
      assistantStatus.title = data.last_seen_at ? `最近在线 ${T.formatDateTime(data.last_seen_at)}` : "";
    } catch (error) {
      if (!destroyed) assistantStatus.textContent = error.message;
    }
  }

  assistantDownload.addEventListener("click", async () => {
    const platform = assistantPlatform.value;
    assistantDownload.disabled = true;
    assistantDownload.textContent = "正在下载…";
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
      showToast("助手已下载", { type: "success" });
      await loadAssistantStatus();
    } catch (error) {
      showToast(error.message, { type: "error" });
    } finally {
      assistantDownload.disabled = false;
      replace(assistantDownload, icon("arrow-down"), "下载助手");
    }
  });

  assistantRevoke.addEventListener("click", async () => {
    if (!await confirmDialog({ title: "解绑本地助手？", message: "已下载的配置将失效。", confirmText: "解绑" })) return;
    try {
      await api.post("api/course-selection/assistant/revoke");
      await loadAssistantStatus();
      showToast("已解绑", { type: "success" });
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
      const ok = await confirmDialog({
        title: "开始抢课？",
        message: "将按志愿顺序尝试，直到选课成功或批次结束。",
        confirmText: "开始",
      });
      if (!ok) return;
      try {
        const result = await api.post(`api/course-selection/plans/${plan.id}/run`);
        plans = plans.map((p) => p.id === plan.id ? result : p);
        renderPlans();
        schedulePoll();
        showToast("抢课已开始", { type: "success" });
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
    setupTitle.textContent = visible.length ? "调整志愿" : "添加志愿";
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
      }, plan.status === "failed" ? "重试" : "立即抢课");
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
          h("span", { class: "selection-plan-attempts" }, `已尝试 ${plan.attempts || 0} 轮`)),
        h("div", { class: "selection-plan-content" },
          h("div", { class: "selection-plan-title" },
            h("h3", {}, plan.turn_name || `批次 ${plan.turn_id}`),
            ["scheduled", "failed"].includes(plan.status) ? h("div", { class: "button-row" }, runBtn, cancelBtn) : null),
          h("div", { class: "selection-metrics" },
            metric("开放时间", T.formatDateTime(plan.start_at)),
            metric("下次尝试", plan.next_attempt_at ? T.formatDateTime(plan.next_attempt_at) : plan.status === "running" ? "正在进行" : "等待调度", plan.next_attempt_at ? "is-accent" : ""),
            metric("选课结果", plan.result_text || "尚未选中", plan.result_text ? "is-success" : "")),
          h("ol", { class: "selection-plan-lessons" },
            ...(plan.lessons || []).map((lesson, index) => h("li", {
              class: lesson.id === plan.selected_lesson_id ? "is-selected" : "",
            }, h("span", {}, index + 1), h("strong", {}, lesson.name), lesson.id === plan.selected_lesson_id ? icon("check") : null))),
          plan.last_error ? h("div", { class: `selection-feedback ${plan.status === "failed" ? "is-error" : ""}` },
            icon(plan.status === "failed" ? "alert" : "info"), h("p", {}, plan.last_error)) : null,
          events.length ? h("details", {
            class: "selection-events", dataset: { planId: plan.id }, open: openEvents.has(String(plan.id)),
          },
            h("summary", {}, h("span", {}, icon("list"), `运行记录 · ${events.length}`)),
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
    turnMeta.hidden = turns.length > 0;
    if (!turns.length) replace(turnMeta, h("p", { class: "hint" }, "暂无可选批次"));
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
      replace(lessonHost, h("div", { class: "selection-empty" }, "没有匹配的课程"));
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
      replace(chosenHost, h("div", { class: "selection-empty selection-chosen-empty" }, "从左侧添加课程"));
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
    saveBtn.textContent = "正在保存…";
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
      showToast("志愿已保存", { type: "success" });
    } catch (error) {
      showToast(error.message, { type: "error" });
    } finally {
      saving = false;
      saveBtn.textContent = "保存并抢课";
      renderChosen();
    }
  }

  renderTurns();
  loadAssistantStatus();
  loadPlans();
  loadTurns();
}
