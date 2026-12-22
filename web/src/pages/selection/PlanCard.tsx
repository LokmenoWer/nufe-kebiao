import { CheckCircle2, CircleDot, Info, ListChecks, Trash2, Zap } from "lucide-react";
import { cx, Spinner } from "../../components/UI";
import { pendingLessonIds } from "../../lib/selection.js";
import { formatDateTime } from "../../lib/time.js";
import type { SelectionPlan } from "../../types";
import { checkingRaceResult, MODE_LABELS } from "./modes";

const PLAN_STATUS: Record<string, [string, string]> = {
  scheduled: ["等待选课开放", "scheduled"],
  running: ["正在抢课", "running"],
  monitoring: ["等待第一志愿空位", "running"],
  success: ["选课成功", "success"],
  failed: ["需要处理", "failed"],
  cancelled: ["已取消", "cancelled"],
};
const EVENT_STAGE: Record<string, string> = {
  submit: "提交选课",
  poll: "查询结果",
  result: "选课结果",
  reconcile: "核对课表",
  schedule: "等待执行",
  internal: "系统错误",
  drop: "退掉备选",
  restore: "恢复备选",
};
const EVENT_STATUS: Record<string, string> = {
  started: "已发起",
  accepted: "已受理",
  resume: "继续查询",
  stopped: "已停止",
  success: "成功",
  retryable: "可重试",
  rejected: "未通过",
  retry: "等待重试",
  failed: "失败",
};

function planStatus(plan: SelectionPlan, selected: number): [string, string] {
  if (plan.mode === "race" && selected) {
    if (plan.status === "failed") return ["已有选中课程 · 请核对结果", "failed"];
    if (pendingLessonIds(plan).length) return [`已选中 ${selected} 门 · 正在核对其余请求`, "running"];
    if (selected > 1) return [`已选中 ${selected} 门 · 请核对结果`, "success"];
  }
  if (selected && plan.mode === "multiple" && ["scheduled", "running"].includes(plan.status))
    return [`已选 ${selected} / ${plan.limit_count || plan.target_count || "?"} 门 · 继续`, "running"];
  if (plan.status === "failed" && selected) return ["部分选中", "partial"];
  if (plan.status === "scheduled" && plan.next_attempt_at) return ["持续重试中", "running"];
  return PLAN_STATUS[plan.status] || [plan.status, "scheduled"];
}

interface Props {
  plan: SelectionPlan;
  busy: boolean;
  disabled: boolean;
  onRun: () => void;
  onCancel: () => void;
}

export function PlanCard({ plan, busy, disabled, onRun, onCancel }: Props) {
  const selectedIds =
    plan.selected_lesson_ids ?? (plan.selected_lesson_id == null ? [] : [plan.selected_lesson_id]);
  const [status, tone] = planStatus(plan, selectedIds.length);
  const pendingIds = pendingLessonIds(plan);
  const lessons = plan.lessons || [];
  const checking = checkingRaceResult(plan);
  const monitorOnly =
    plan.monitor_first &&
    (selectedIds.length > 0 || plan.monitor_started) &&
    !selectedIds.includes(lessons[0]?.id || -1);
  const now = Date.now() / 1000;
  const canRun = !monitorOnly && plan.start_at <= now && now <= plan.end_at;
  const runTitle = monitorOnly
    ? "请打开本地助手继续监控"
    : canRun
      ? "立即执行抢课计划"
      : now > plan.end_at
        ? "批次已结束"
        : "选课开放后可手动开始";
  const nextAttempt = plan.next_attempt_at
    ? formatDateTime(plan.next_attempt_at)
    : plan.status === "running"
      ? "正在进行"
      : plan.status === "monitoring"
        ? "等待本地助手"
        : plan.status === "scheduled"
          ? "等待执行"
          : "—";
  return (
    <article className={`plan-card ${tone}`}>
      <div className="plan-band">
        <span>
          <CircleDot />
          {status}
        </span>
        <span>已尝试 {plan.attempts || 0} 轮</span>
      </div>
      <div className="plan-content">
        <div className="plan-title">
          <div>
            <h3>{plan.turn_name || `批次 ${plan.turn_id}`}</h3>
            <p>
              {MODE_LABELS[plan.mode]}
              {plan.monitor_first ? " · 监控第一志愿" : ""}
            </p>
          </div>
          <div className="button-row" aria-busy={busy}>
            {busy && <Spinner label="正在更新计划" />}
            {["scheduled", "failed"].includes(plan.status) && (
              <button
                className="button small secondary"
                disabled={disabled || !canRun}
                title={runTitle}
                onClick={onRun}
              >
                <Zap />
                {checking ? "继续核对" : plan.status === "failed" ? "重试" : "立即抢课"}
              </button>
            )}
            {["scheduled", "failed", "monitoring", "success"].includes(plan.status) && (
              <button
                className="button small ghost"
                disabled={disabled || !!pendingIds.length}
                title={pendingIds.length ? "请等待学校确认已提交的请求" : undefined}
                onClick={onCancel}
              >
                <Trash2 /> {plan.status === "success" ? "移除记录" : "取消计划"}
              </button>
            )}
          </div>
        </div>
        <div className="plan-metrics">
          <div>
            <span>开放时间</span>
            <strong>{formatDateTime(plan.start_at)}</strong>
          </div>
          <div>
            <span>{checking ? "下次核对" : "下次尝试"}</span>
            <strong>{nextAttempt}</strong>
          </div>
          <div>
            <span>选课结果</span>
            <strong className={plan.result_text ? "success-text" : ""}>
              {plan.result_text || "尚未选中"}
            </strong>
          </div>
        </div>
        <ol className="plan-lessons">
          {lessons.map((lesson, index) => {
            const selected = selectedIds.includes(lesson.id) || lesson.id === plan.selected_lesson_id;
            const pending = pendingIds.includes(lesson.id);
            return (
              <li className={cx(selected && "selected", pending && "pending")} key={lesson.id}>
                <span>{index + 1}</span>
                <strong>{lesson.name}</strong>
                {plan.mode === "race" && lesson.code && <code>{lesson.code}</code>}
                {selected && <CheckCircle2 aria-label="已选中" />}
                {pending && <small>待确认</small>}
              </li>
            );
          })}
        </ol>
        {pendingIds.length > 0 && (
          <div className="plan-feedback">
            <Info />
            已提交的请求正在等待学校确认，暂时不能取消计划。
          </div>
        )}
        {plan.mode === "race" && selectedIds.length > 1 && (
          <div className="plan-feedback race-notice">
            <Info />
            有多个志愿选中。请到教务系统核对，系统不会自动退课。
          </div>
        )}
        {plan.last_error && (
          <div className={`plan-feedback ${plan.status === "failed" ? "error" : ""}`}>
            <Info />
            {plan.last_error}
          </div>
        )}
        {plan.events?.length ? (
          <details className="plan-events">
            <summary>
              <ListChecks /> 运行记录 · {plan.events.length}
            </summary>
            <ol>
              {[...plan.events].reverse().map((event, index) => {
                const rank = lessons.findIndex((lesson) => lesson.id === event.lesson_id);
                return (
                  <li key={`${event.time}-${index}`}>
                    <i />
                    <div>
                      <strong>
                        {rank >= 0 && `第 ${rank + 1} 志愿 · ${lessons[rank].name} · `}
                        {EVENT_STAGE[event.stage] || event.stage}
                        <span>{EVENT_STATUS[event.status] || event.status}</span>
                        <time>{formatDateTime(event.time)}</time>
                      </strong>
                      {event.message && <p>{event.message}</p>}
                      {event.request_id && <code>请求 {event.request_id}</code>}
                    </div>
                  </li>
                );
              })}
            </ol>
          </details>
        ) : null}
      </div>
    </article>
  );
}
