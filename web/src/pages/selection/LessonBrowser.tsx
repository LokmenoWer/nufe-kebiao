import { ArrowDown, Check, Copy, Info, Plus, RefreshCw, Search, X } from "lucide-react";
import { memo, useCallback, useMemo, useState } from "react";
import { EmptyState, Spinner, cx } from "../../components/UI";
import { CHOICE_LIMIT } from "../../lib/selection.js";
import type { SelectionLesson, SelectionTurn } from "../../types";
import { filterLessons, seatStatus } from "./lessons.js";
import { useCatalog, type ChooseLessons } from "./useCatalog";
import { useRequestCopy } from "./useRequestCopy";

interface Props {
  turn: SelectionTurn;
  visible: boolean;
  disabled: boolean;
  chosen: SelectionLesson[];
  onChoose: ChooseLessons;
}

export function LessonBrowser({ turn, visible, disabled, chosen, onChoose }: Props) {
  const { catalog, loading, error, stale, scope, load } = useCatalog(turn, visible, onChoose);
  const [query, setQuery] = useState("");
  const [availableOnly, setAvailableOnly] = useState(false);
  const { copy, copying, copied, manual, dismiss } = useRequestCopy(turn, visible && !loading);
  const filtered = useMemo(
    () => filterLessons(catalog?.lessons || [], query, availableOnly),
    [catalog?.lessons, query, availableOnly],
  );

  const tabs = catalog?.tabs || [];
  const active = error || loading ? scope : catalog?.active_scope;
  const showDefault =
    catalog?.active_scope === "default" ||
    tabs.filter((item) => ["plan", "public", "retake"].includes(item.id)).length > 1;
  const scopes = showDefault ? [{ id: "default", label: "默认" }, ...tabs] : tabs;
  const hasFilters = !!query.trim() || availableOnly;
  const atLimit = chosen.length >= CHOICE_LIMIT;

  const add = useCallback(
    (lesson: SelectionLesson) => {
      onChoose((items) => {
        if (items.length >= CHOICE_LIMIT || items.some((item) => item.id === lesson.id)) return items;
        return [...items, lesson];
      });
    },
    [onChoose],
  );

  function renderLessons() {
    if (loading)
      return (
        <div className="center-loading" role="status">
          <Spinner /> 正在读取可选教学班…
        </div>
      );
    if (!error && filtered.length) {
      return filtered.map((lesson) => (
        <LessonCard
          key={lesson.id}
          lesson={lesson}
          rank={chosen.findIndex((item) => item.id === lesson.id)}
          disabled={disabled || atLimit}
          copying={copying}
          isCopied={copied === lesson.id}
          onCopy={copy}
          onAdd={add}
        />
      ));
    }
    if (!error && hasFilters)
      return (
        <EmptyState
          icon={<Search />}
          title="没有匹配的课程"
          text="更换关键词或取消余量筛选再试。"
          action={
            <button
              className="button secondary"
              onClick={() => {
                setQuery("");
                setAvailableOnly(false);
              }}
            >
              清除筛选
            </button>
          }
        />
      );
    return (
      <EmptyState
        icon={error ? <Info /> : <Search />}
        title={error ? "教学班读取失败" : "暂无可选课程"}
        text={error || "切换课程分类，或稍后再试。"}
        action={
          <button className="button secondary" onClick={() => load(scope)}>
            <RefreshCw /> 重新读取
          </button>
        }
      />
    );
  }

  return (
    <section className="lesson-browser" aria-label="可选教学班">
      {tabs.length > 1 && (
        <div className="scope-tabs" role="group" aria-label="课程分类">
          {scopes.map((item) => (
            <button
              key={item.id}
              aria-pressed={active === item.id}
              className={active === item.id ? "active" : ""}
              disabled={loading}
              onClick={() => {
                if (active !== item.id || error) load(item.id);
              }}
            >
              {item.label}
            </button>
          ))}
        </div>
      )}
      <div className="browser-tools">
        <label className="search-field">
          <Search />
          <input
            id="catalog-search"
            type="search"
            aria-label="搜索课程、教师、时间或校区"
            placeholder="搜索课程、教师、时间或校区"
            value={query}
            onChange={(event) => setQuery(event.target.value)}
          />
        </label>
      </div>
      {!loading && !error && (
        <div className="catalog-summary">
          <label className="check-row">
            <input
              type="checkbox"
              checked={availableOnly}
              onChange={(event) => setAvailableOnly(event.target.checked)}
            />
            仅看有余量
          </label>
          <span role="status">{atLimit ? "志愿已满" : `${filtered.length} 个教学班`}</span>
          <button className="preference-jump" onClick={() => document.getElementById("preferences")?.focus()}>
            查看志愿 ({chosen.length}) <ArrowDown />
          </button>
        </div>
      )}
      {!loading && !error && catalog?.truncated && (
        <div className="catalog-note">
          <Info />
          当前分类共 {catalog.total} 个教学班，搜索仅覆盖已加载的前 {catalog.lessons.length} 个。
        </div>
      )}
      {stale && (
        <div className="catalog-note" role="status">
          <Info />
          人数更新失败，正在显示上次结果，将自动重试。
        </div>
      )}
      {manual && (
        <div className="manual-curl-box">
          <div className="manual-curl-head">
            <span>{manual.name} · 手动复制 cURL（含当前登录凭证，请勿分享）</span>
            <button className="button small ghost" onClick={dismiss} aria-label="关闭手动复制">
              <X />
            </button>
          </div>
          <textarea
            className="manual-copy"
            readOnly
            value={manual.command}
            onFocus={(e) => e.currentTarget.select()}
            aria-label="选课 cURL 命令，手动全选复制"
          />
        </div>
      )}
      <div className="lesson-catalog" aria-busy={loading}>
        {renderLessons()}
      </div>
    </section>
  );
}

interface LessonCardProps {
  lesson: SelectionLesson;
  rank: number;
  disabled: boolean;
  copying: number | null;
  isCopied: boolean;
  onAdd: (lesson: SelectionLesson) => void;
  onCopy: (lesson: SelectionLesson) => void;
}

const LessonCard = memo(function LessonCard({
  lesson,
  rank,
  disabled,
  copying,
  isCopied,
  onAdd,
  onCopy,
}: LessonCardProps) {
  const status = seatStatus(lesson);
  const label = lesson.selected ? "已选" : rank >= 0 ? `第 ${rank + 1} 志愿` : "加入";
  return (
    <article className={cx("catalog-lesson", rank >= 0 && "added")}>
      <div className="catalog-main">
        <div>
          <strong>{lesson.name}</strong>
          <code>{lesson.code}</code>
        </div>
        {lesson.course_name && lesson.course_name !== lesson.name && <p>{lesson.course_name}</p>}
        <div className="catalog-meta">
          <span>{lesson.teachers?.join("、") || "教师待定"}</span>
          <span>{lesson.time || "时间待定"}</span>
          <span>{lesson.campus || "校区待定"}</span>
        </div>
        <span className={cx("enrollment", status)}>
          已选 {lesson.selected_count ?? "—"} / {lesson.limit_count ?? "—"}
          {status === "full" && " · 已满"}
        </span>
      </div>
      <div className="catalog-actions">
        <button
          className={cx("button small", rank >= 0 ? "secondary" : "primary")}
          disabled={disabled || lesson.selected || rank >= 0}
          aria-label={`${label} ${lesson.name}`}
          onClick={() => onAdd(lesson)}
        >
          {!lesson.selected && (rank >= 0 ? <Check /> : <Plus />)}
          {label}
        </button>
        <button
          className={cx("button small ghost catalog-curl", isCopied && "copied")}
          title="复制选课请求，含登录凭证，请勿分享"
          aria-label={`拷贝 ${lesson.name} 为 cURL`}
          disabled={copying !== null}
          onClick={() => onCopy(lesson)}
        >
          {copying === lesson.id ? <Spinner /> : isCopied ? <Check /> : <Copy />}
          <span>{isCopied ? "已复制" : "cURL"}</span>
        </button>
      </div>
    </article>
  );
});
