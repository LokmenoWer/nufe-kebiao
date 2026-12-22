import { ArrowDown, ArrowUp, GripVertical, Info, ListChecks, X, Zap } from "lucide-react";
import { useState, type DragEvent } from "react";
import { Spinner, cx } from "../../components/UI";
import { CHOICE_LIMIT, reorderChoiceIds } from "../../lib/selection.js";
import type { SelectionLesson, SelectionPlan } from "../../types";

interface Props {
  chosen: SelectionLesson[];
  onChoose: (lessons: SelectionLesson[]) => void;
  disabled: boolean;
  locked: boolean;
  mode: SelectionPlan["mode"];
  monitorFirst: boolean;
  onMonitorChange: (value: boolean) => void;
  canSave: boolean;
  saving: boolean;
  onSave: () => void;
}

export function Preferences({
  chosen,
  onChoose,
  disabled,
  locked,
  mode,
  monitorFirst,
  onMonitorChange,
  canSave,
  saving,
  onSave,
}: Props) {
  const [dragged, setDragged] = useState<SelectionLesson | null>(null);
  const [behavior, setBehavior] = useState<"insert" | "swap">("insert");
  const [announcement, setAnnouncement] = useState("");

  const move = (
    lesson: SelectionLesson,
    target: SelectionLesson,
    behavior: "swap" | "insert" = "swap",
    after = false,
  ) => {
    if (disabled || !target || lesson === target) return;
    const byId = new Map(chosen.map((item) => [item.id, item]));
    const ids: number[] = reorderChoiceIds([...byId.keys()], lesson.id, target.id, after, behavior);
    onChoose(ids.map((id) => byId.get(id)!));
    setAnnouncement(`${lesson.name} 已移到第 ${ids.indexOf(lesson.id) + 1} 志愿`);
  };

  const drop = (event: DragEvent, target: SelectionLesson) => {
    event.preventDefault();
    if (!dragged) return;
    const rect = event.currentTarget.getBoundingClientRect();
    move(dragged, target, behavior, event.clientY > rect.top + rect.height / 2);
    setDragged(null);
  };

  const buttonText = mode === "race" && chosen.length < 2 ? "并行抢课至少需要 2 个志愿" : "保存抢课计划";

  return (
    <section id="preferences" tabIndex={-1} className="preference-panel" aria-labelledby="preferences-title">
      <div className="preference-head">
        <h3 id="preferences-title">
          志愿顺序{" "}
          <span aria-live="polite">
            {chosen.length} / {CHOICE_LIMIT}
          </span>
        </h3>
        <button
          className="preference-jump"
          onClick={() => document.getElementById("catalog-search")?.focus()}
        >
          <ArrowUp /> 选课列表
        </button>
      </div>
      <div className="preference-tip">
        <span>拖动或点击箭头调整顺序</span>
        <button disabled={disabled} onClick={() => setBehavior(behavior === "insert" ? "swap" : "insert")}>
          {behavior === "insert" ? "拖动：插入" : "拖动：互换"}
        </button>
      </div>
      {mode === "single" && (
        <div className="monitor-option">
          <label className="check-row">
            <input
              type="checkbox"
              disabled={disabled}
              checked={monitorFirst}
              onChange={(e) => onMonitorChange(e.target.checked)}
            />
            <span>
              有空位时自动换到第一志愿 <small>仅本地助手</small>
            </span>
          </label>
          {monitorFirst && (
            <p>
              <Info />
              系统会先退掉备选再尝试第一志愿。若未抢到，备选也可能无法恢复。
            </p>
          )}
        </div>
      )}
      <span className="selection-sr-only" role="status">
        {announcement}
      </span>
      {chosen.length ? (
        <ol className="preference-list">
          {chosen.map((lesson, index) => (
            <li
              className={cx("preference-item", dragged === lesson && "dragging")}
              key={lesson.id}
              draggable={!disabled}
              onDragStart={() => setDragged(lesson)}
              onDragEnd={() => setDragged(null)}
              onDragOver={(e) => e.preventDefault()}
              onDrop={(event) => drop(event, lesson)}
            >
              <GripVertical className="drag-handle" aria-hidden />
              <span className="preference-rank">{index + 1}</span>
              <div className="preference-detail">
                <strong>{lesson.name || `教学班 ${lesson.id}`}</strong>
                <span>{lesson.teachers?.join("、") || "教师待定"}</span>
                <small>
                  {[lesson.code, lesson.course_name, lesson.time || "时间待定", lesson.campus]
                    .filter(Boolean)
                    .join(" · ")}
                </small>
              </div>
              <div className="preference-actions">
                <button
                  disabled={disabled || index === 0}
                  onClick={() => move(lesson, chosen[index - 1])}
                  aria-label={`上移 ${lesson.name}`}
                >
                  <ArrowUp />
                </button>
                <button
                  disabled={disabled || index === chosen.length - 1}
                  onClick={() => move(lesson, chosen[index + 1])}
                  aria-label={`下移 ${lesson.name}`}
                >
                  <ArrowDown />
                </button>
                <button
                  disabled={disabled}
                  onClick={() => {
                    onChoose(chosen.filter((item) => item.id !== lesson.id));
                    setAnnouncement(`已移除 ${lesson.name}`);
                  }}
                  aria-label={`移除 ${lesson.name}`}
                >
                  <X />
                </button>
              </div>
            </li>
          ))}
        </ol>
      ) : (
        <div className="preference-empty">
          <ListChecks />
          <strong>还没有志愿</strong>
          <span>从课程列表中加入想上的课</span>
        </div>
      )}
      {!locked && (
        <button
          className="button primary full save-plan"
          disabled={!canSave || disabled || saving}
          onClick={onSave}
        >
          {saving ? <Spinner /> : <Zap />}
          {saving ? "正在保存…" : buttonText}
        </button>
      )}
    </section>
  );
}
