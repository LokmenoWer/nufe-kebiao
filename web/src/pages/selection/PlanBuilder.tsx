import { Clock3, Info, Zap } from "lucide-react";
import { useState } from "react";
import { api } from "../../api";
import { useFeedback } from "../../components/Feedback";
import { CHOICE_LIMIT, pendingLessonIds, selectionPlanBody } from "../../lib/selection.js";
import { formatDateTime } from "../../lib/time.js";
import type { SelectionLesson, SelectionPlan } from "../../types";
import { LessonBrowser } from "./LessonBrowser";
import { Preferences } from "./Preferences";
import { MODES, MODE_LABELS, raceNotice, RACE_RULE } from "./modes";
import type { ChooseLessons } from "./useCatalog";
import type { Turn, usePlans } from "./usePlans";

type Mode = SelectionPlan["mode"];

interface Props {
  data: ReturnType<typeof usePlans>;
  visible: boolean;
  selectedKey: string;
  onSelect: (key: string) => void;
  chosen: SelectionLesson[];
  onChoose: ChooseLessons;
}

export function turnKey(turn: Turn) {
  return `${turn.student_id}-${turn.id}`;
}

function ModeNote({ mode, turn }: { mode: Mode; turn?: Turn }) {
  if (mode === "race")
    return (
      <>
        <strong>加入 2–{CHOICE_LIMIT} 个志愿。</strong>
        {RACE_RULE}
        <p className="race-notice">{raceNotice(turn?.limit_count)}</p>
      </>
    );
  if (mode === "multiple") {
    const limit = turn?.limit_count ? `本批次最多选 ${turn.limit_count} 门。` : "";
    return (
      <>
        {limit}可排 1–{CHOICE_LIMIT} 个志愿，按顺序尝试，达到批次限选门数即完成。
      </>
    );
  }
  return <>按志愿顺序尝试，未选中才尝试下一项。抢到 1 门即完成。</>;
}

export function PlanBuilder({ data, visible, selectedKey: key, onSelect, chosen, onChoose }: Props) {
  const { turns, plans, busyTurn, update, loading, error } = data;
  const [mode, setMode] = useState<Mode>("single");
  const [monitorFirst, setMonitorFirst] = useState(false);
  const [saving, setSaving] = useState(false);
  const { confirm } = useFeedback();

  const turn = turns.find((item) => turnKey(item) === key);
  const plan = plans.find((item) => item.turn_id === turn?.id);
  const locked =
    !!plan && (["running", "monitoring"].includes(plan.status) || pendingLessonIds(plan).length > 0);
  const disabled = locked || busyTurn !== null;
  const body = selectionPlanBody(
    turn,
    chosen.map((lesson) => lesson.id),
    mode,
    monitorFirst,
  );
  const severalStudents = new Set(turns.map((item) => item.student_id)).size > 1;

  const selectTurn = (nextKey: string) => {
    const next = turns.find((item) => turnKey(item) === nextKey);
    const existing = plans.find(
      (item) =>
        item.turn_id === next?.id && (item.student_id == null || item.student_id === next?.student_id),
    );
    const defaultMode = (next?.limit_count || 1) > 1 ? "multiple" : "single";
    onSelect(nextKey);
    onChoose(existing && existing.status !== "success" ? existing.lessons || [] : []);
    setMode(existing?.mode || (!turn && mode === "race" ? "race" : defaultMode));
    setMonitorFirst(Boolean(existing?.mode === "single" && existing.monitor_first));
  };

  const save = async () => {
    if (!turn || !body || disabled || saving) return;
    if (
      mode === "race" &&
      !(await confirm({
        title: `并行提交这 ${chosen.length} 个志愿？`,
        message: RACE_RULE + raceNotice(turn.limit_count),
        confirmText: "保存并行计划",
      }))
    )
      return;
    if (
      mode === "single" &&
      monitorFirst &&
      !(await confirm({
        title: "允许自动退掉备选课程？",
        message:
          "第一志愿出现空位后，系统会先退掉备选课程再尝试选课。如果没有抢到，会尝试恢复备选。恢复失败时，两门课程都可能未选中，请立即前往教务系统处理。",
        confirmText: "允许自动退课",
        danger: true,
      }))
    )
      return;
    setSaving(true);
    try {
      await update(
        turn.id,
        () => api.put<SelectionPlan>("api/course-selection/plans", body),
        mode === "race" ? "并行计划已保存，选课开放后自动开始" : "抢课计划已保存，选课开放后将按志愿顺序尝试",
      );
    } finally {
      setSaving(false);
    }
  };

  return (
    <section className="selection-builder" aria-labelledby="builder-title">
      <div className="builder-head">
        <h2 id="builder-title">{plan ? "调整志愿" : "创建抢课计划"}</h2>
        <div className="segmented" role="group" aria-label="抢课模式">
          {MODES.map((value) => (
            <button
              key={value}
              disabled={disabled}
              aria-pressed={mode === value}
              className={mode === value ? "active" : ""}
              onClick={() => {
                setMode(value);
                if (value !== "single") setMonitorFirst(false);
              }}
            >
              {value === "race" && <Zap />}
              {MODE_LABELS[value]}
            </button>
          ))}
        </div>
      </div>
      <div className="builder-note" aria-live="polite">
        <ModeNote mode={mode} turn={turn} />
      </div>
      <div className="turn-picker">
        <label className="field">
          <span>选课批次</span>
          <select
            className="select"
            value={turn ? key : ""}
            onChange={(event) => selectTurn(event.target.value)}
            disabled={!turns.length || busyTurn !== null}
          >
            <option value="">
              {turns.length
                ? "请选择要参加的选课批次"
                : loading
                  ? "正在读取选课批次…"
                  : error
                    ? "批次读取失败"
                    : "当前没有可见的选课批次"}
            </option>
            {turns.map((item) => (
              <option key={turnKey(item)} value={turnKey(item)}>
                {item.name}
                {severalStudents && ` · ${item.studentCode || item.student_id}`}
              </option>
            ))}
          </select>
        </label>
        {turn && (
          <div className="turn-info">
            <Clock3 />
            <div>
              <strong>
                {turn.start_text || `${formatDateTime(turn.start_at)} – ${formatDateTime(turn.end_at)}`}
              </strong>
              <span>{turn.rules?.join(" · ") || "请遵守学校选课规则"}</span>
            </div>
          </div>
        )}
      </div>
      {plan?.student_id != null && plan.student_id !== turn?.student_id && (
        <div className="plan-feedback" role="status">
          <Info />
          这个批次已有其他学号的计划，保存后会替换原计划。
        </div>
      )}
      {locked && (
        <div className="plan-feedback" role="status">
          <Info />
          计划正在执行、监控或等待学校确认，暂时不能修改志愿。
        </div>
      )}
      {turn && (
        <div className="selection-workspace" key={key}>
          <LessonBrowser
            turn={turn}
            visible={visible}
            disabled={disabled}
            chosen={chosen}
            onChoose={onChoose}
          />
          <Preferences
            chosen={chosen}
            onChoose={onChoose}
            disabled={disabled}
            locked={locked}
            mode={mode}
            monitorFirst={monitorFirst}
            onMonitorChange={setMonitorFirst}
            canSave={!!body}
            saving={saving}
            onSave={save}
          />
        </div>
      )}
    </section>
  );
}
