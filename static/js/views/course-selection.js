import { api, withQuery } from "../api.js";
import { h, replace } from "../dom.js";
import { icon } from "../icons.js";
import { openDialog, confirmDialog } from "../components/dialog.js";
import { showToast } from "../components/toast.js";
import { createVpnShortcut } from "../components/vpn-shortcut.js";
import * as T from "../time.js";

const STATUS = {
  scheduled: "待到点执行",
  running: "正在抢课",
  success: "选课成功",
  failed: "未选中",
  cancelled: "已取消",
};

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
  const turnSelect = h("select", {
    class: "select selection-turn-select", "aria-label": "选课批次",
    onChange: () => selectTurn(Number(turnSelect.value)),
  });
  const refreshBtn = h("button", { type: "button", class: "btn btn-sm", onClick: () => loadTurns(true) },
    icon("refresh"), "刷新批次");
  const turnMeta = h("p", { class: "hint selection-turn-meta" });
  const search = h("input", {
    type: "search", placeholder: "搜索课程、教师、上课时间",
    "aria-label": "搜索可选教学班",
    onInput: () => renderLessons(),
  });
  const lessonHost = h("div", { class: "selection-lessons" });
  const chosenHost = h("div", { class: "selection-chosen" });
  const saveBtn = h("button", { type: "button", class: "btn btn-primary", onClick: () => save() }, "保存并启用抢课");
  const editor = h("div", { class: "selection-editor", hidden: true },
    h("div", { class: "selection-search" }, search),
    h("div", { class: "selection-columns" },
      h("section", { class: "selection-browser" },
        h("h3", {}, "可选教学班"),
        lessonHost),
      h("section", { class: "selection-priority" },
        h("h3", {}, "志愿顺序"),
        h("p", { class: "hint" }, "从第一志愿开始尝试，未选中才尝试下一项，最多 10 项。"),
        chosenHost,
        saveBtn)));
  const message = h("p", { class: "form-error", role: "status" });
  const vpnShortcut = createVpnShortcut({
    onOpenSettings: () => onOpenSettings?.("vpn"),
    onChanged: () => loadTurns(),
  });
  const content = h("div", { class: "selection-body" },
    h("header", { class: "selection-head" },
      h("div", {},
        h("h2", {}, "抢课"),
        h("p", { class: "hint" }, "服务器到点直接提交最终选课请求，无需保持页面在线。")),
      h("button", { type: "button", class: "btn btn-icon btn-ghost", "aria-label": "关闭", onClick: () => dialog.close() }, icon("x"))),
    vpnShortcut.el,
    planHost,
    h("div", { class: "selection-turn-row" }, turnSelect, refreshBtn),
    turnMeta,
    message,
    editor);
  const dialog = openDialog({
    className: "modal selection-dialog", label: "抢课", content,
    onClose: () => {
      destroyed = true;
      window.clearTimeout(pollTimer);
      vpnShortcut.destroy();
    },
  });

  function planForTurn(turnId) {
    return plans.find((p) => p.turn_id === turnId && p.status !== "cancelled") || null;
  }

  function schedulePoll() {
    window.clearTimeout(pollTimer);
    if (plans.some((p) => p.status === "running")) {
      pollTimer = window.setTimeout(() => loadPlans(), 2000);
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
        title: "立即提交选课请求？",
        message: `将从第一志愿“${first?.name || "未设置"}”开始直接提交；未选中时按顺序尝试后续志愿。`,
        confirmText: "立即抢课",
      });
      if (!ok) return;
      try {
        const result = await api.post(`api/course-selection/plans/${plan.id}/run`);
        plans = plans.map((p) => p.id === plan.id ? result : p);
        renderPlans();
        schedulePoll();
        showToast("已开始提交选课请求", { type: "success" });
      } catch (error) {
        showToast(error.message, { type: "error" });
      }
    };
  }

  function renderPlans() {
    const visible = plans.filter((p) => p.status !== "cancelled");
    if (!visible.length) {
      replace(planHost);
      return;
    }
    replace(planHost, ...visible.map((plan) => {
      const now = Date.now() / 1000;
      const canRun = ["scheduled", "failed"].includes(plan.status) && plan.start_at <= now && now <= plan.end_at;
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
      return h("article", { class: `selection-plan is-${plan.status}` },
        h("div", { class: "selection-plan-top" },
          h("strong", {}, plan.turn_name || `批次 ${plan.turn_id}`),
          h("span", { class: "pill" }, STATUS[plan.status] || plan.status)),
        h("p", { class: "hint" }, `${T.formatDateTime(plan.start_at)} 开始 · 第 ${plan.attempts || 0} 次执行`),
        h("ol", { class: "selection-plan-lessons" },
          ...(plan.lessons || []).map((lesson) => h("li", {
            class: lesson.id === plan.selected_lesson_id ? "is-selected" : "",
          }, lesson.name, lesson.id === plan.selected_lesson_id ? "（已选中）" : ""))),
        plan.result_text ? h("p", { class: "selection-result" }, plan.result_text) : null,
        plan.last_error ? h("p", { class: "form-error" }, plan.last_error) : null,
        ["scheduled", "failed"].includes(plan.status) ? h("div", { class: "button-row" }, runBtn, cancelBtn) : null);
    }));
  }

  async function loadTurns(manual = false) {
    if (loading) return;
    loading = true;
    message.textContent = "";
    refreshBtn.disabled = true;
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
    }
  }

  function renderTurns() {
    replace(turnSelect,
      h("option", { value: "" }, turns.length ? "请选择选课批次" : "当前没有可见选课批次"),
      ...turns.map((turn) => h("option", { value: turn.id }, turn.name)));
    turnSelect.disabled = !turns.length;
    editor.hidden = true;
    currentTurn = null;
    catalog = null;
    turnMeta.textContent = turns.length ? "批次开放状态与课程以学校实时返回为准。" : "学校尚未发布当前账号可进入的批次，可稍后刷新。";
  }

  async function selectTurn(turnId) {
    currentTurn = turns.find((turn) => turn.id === turnId) || null;
    catalog = null;
    chosen = [];
    editor.hidden = !currentTurn;
    if (!currentTurn) {
      turnMeta.textContent = "";
      return;
    }
    const plan = planForTurn(currentTurn.id);
    chosen = plan && ["scheduled", "failed", "running"].includes(plan.status) ? (plan.lessons || []).map((x) => x.id) : [];
    turnMeta.textContent = `${currentTurn.start_text || T.formatDateTime(currentTurn.start_at)} · ${currentTurn.rules?.join("；") || "按学校规则选课"}`;
    lessonHost.textContent = "正在读取可选教学班…";
    renderChosen();
    saveBtn.hidden = Boolean(plan && ["running", "success"].includes(plan.status));
    try {
      const data = await api.get(withQuery(`api/course-selection/turns/${currentTurn.id}/lessons`, {
        student_id: currentTurn.student_id,
      }));
      if (destroyed || currentTurn?.id !== turnId) return;
      catalog = data;
      renderLessons();
      renderChosen();
      if (data.truncated) message.textContent = "课程较多，目前只显示前 500 个教学班，请使用搜索缩小范围。";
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
    if (!filtered.length) {
      replace(lessonHost, h("p", { class: "hint selection-empty" }, "没有匹配的教学班。"));
      return;
    }
    replace(lessonHost, ...filtered.map((lesson) => {
      const index = chosen.indexOf(lesson.id);
      const added = index >= 0;
      const addBtn = h("button", {
        type: "button", class: "btn btn-sm", disabled: lesson.selected || added || chosen.length >= 10,
        onClick: () => {
          if (!chosen.includes(lesson.id) && chosen.length < 10) chosen.push(lesson.id);
          renderLessons();
          renderChosen();
        },
      }, lesson.selected ? "教务已选" : added ? `第 ${index + 1} 志愿` : "加入志愿");
      return h("article", { class: "selection-lesson" },
        h("div", { class: "selection-lesson-main" },
          h("strong", {}, lesson.name),
          h("span", { class: "selection-code" }, `${lesson.code} · ${lesson.course_name}`),
          h("span", { class: "hint" }, `${(lesson.teachers || []).join("、") || "教师待定"} · ${lesson.time || "时间待定"}`),
          h("span", { class: "hint" }, `${lesson.campus || "校区待定"}${lesson.limit_count != null ? ` · 容量 ${lesson.limit_count}` : ""}`)),
        addBtn);
    }));
  }

  function renderChosen() {
    const byId = new Map((catalog?.lessons || plans.find((p) => p.turn_id === currentTurn?.id)?.lessons || [])
      .map((lesson) => [lesson.id, lesson]));
    chosen = chosen.filter((id) => byId.has(id) || !catalog);
    if (!chosen.length) {
      replace(chosenHost, h("p", { class: "hint selection-empty" }, "从左侧加入第一志愿。"));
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
          h("div", { class: "selection-choice-name" }, h("strong", {}, lesson.name), h("span", { class: "hint" }, lesson.time || "")),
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
    saveBtn.textContent = "正在验证并保存…";
    try {
      const plan = await api.request("api/course-selection/plans", {
        method: "PUT",
        body: { student_id: currentTurn.student_id, turn_id: currentTurn.id, lesson_ids: chosen },
      });
      plans = [...plans.filter((p) => p.id !== plan.id), plan];
      renderPlans();
      saveBtn.hidden = false;
      showToast(`抢课计划已启用，将在 ${T.formatDateTime(plan.start_at)} 执行`, { type: "success" });
    } catch (error) {
      showToast(error.message, { type: "error" });
    } finally {
      saving = false;
      saveBtn.textContent = "保存并启用抢课";
      renderChosen();
    }
  }

  renderTurns();
  loadPlans();
  loadTurns();
}
