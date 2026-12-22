import { useEffect, useState, type Dispatch, type SetStateAction } from "react";
import { api, errorMessage, withQuery } from "../../api";
import type { SelectionLesson, SelectionTab, SelectionTurn } from "../../types";
import { updateCounts } from "./lessons.js";

interface Catalog {
  lessons: SelectionLesson[];
  tabs: SelectionTab[];
  active_scope: string;
  truncated: boolean;
  total: number;
}

export type ChooseLessons = Dispatch<SetStateAction<SelectionLesson[]>>;

export function useCatalog(turn: SelectionTurn, visible: boolean, onChoose: ChooseLessons) {
  const [request, setRequest] = useState<{ scope?: string }>({});
  const [catalog, setCatalog] = useState<Catalog>();
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(true);
  const [stale, setStale] = useState(false);

  useEffect(() => {
    const controller = new AbortController();
    const { signal } = controller;
    const path = withQuery(`api/course-selection/turns/${turn.id}/lessons`, {
      student_id: turn.student_id,
      scope: request.scope,
    });
    setLoading(true);
    setError("");
    setStale(false);
    api
      .get<Catalog>(path, { signal })
      .then((data) => {
        if (signal.aborted) return;
        if (!Array.isArray(data?.lessons)) throw new Error("教学班数据格式异常，请重新读取");
        setCatalog(data);
        // Saved plans contain only a subset of the catalog fields. Refresh
        // details for this scope without dropping choices from other scopes.
        onChoose((choices) => {
          if (!choices.length) return choices;
          const available = new Map(data.lessons.map((item) => [item.id, item]));
          return choices.map((lesson) => available.get(lesson.id) ?? lesson);
        });
      })
      .catch((err) => {
        if (!signal.aborted) setError(errorMessage(err));
      })
      .finally(() => {
        if (!signal.aborted) setLoading(false);
      });
    return () => controller.abort();
  }, [turn.id, turn.student_id, request, onChoose]);

  // Key the poll by lesson ids. Two scopes can have equal lengths, and
  // applying a fresh count must keep the existing timer alive.
  const ids = catalog?.lessons.map((lesson) => lesson.id).join(",");
  useEffect(() => {
    if (!visible || loading || error || !ids) return;
    const controller = new AbortController();
    const { signal } = controller;
    const path = withQuery("api/course-selection/lesson-counts", { lesson_ids: ids });
    let pending = false;
    async function refresh() {
      if (document.hidden || pending) return;
      pending = true;
      try {
        const { counts } = await api.get<{ counts: Record<string, number | null> }>(path, { signal });
        if (signal.aborted) return;
        if (!counts || typeof counts !== "object") throw new Error("课程人数数据格式异常");
        setCatalog((current) => {
          if (!current) return current;
          const lessons = updateCounts(current.lessons, counts);
          return lessons === current.lessons ? current : { ...current, lessons };
        });
        setStale(false);
      } catch {
        if (!signal.aborted) setStale(true);
      } finally {
        pending = false;
      }
    }
    void refresh();
    const timer = window.setInterval(refresh, 5000);
    document.addEventListener("visibilitychange", refresh);
    return () => {
      controller.abort();
      window.clearInterval(timer);
      document.removeEventListener("visibilitychange", refresh);
    };
  }, [ids, visible, loading, error]);

  return {
    catalog,
    loading,
    error,
    stale,
    scope: request.scope,
    load: (scope?: string) => setRequest({ scope }),
  };
}
