import { useCallback, useEffect, useRef, useState } from "react";
import { api, errorMessage } from "../../api";
import { useFeedback } from "../../components/Feedback";
import { planPollDelay } from "../../lib/selection.js";
import type { SelectionPlan, SelectionTurn } from "../../types";

type Plan = SelectionPlan & { student_id?: number };
interface PlanList {
  plans: Plan[];
  server_time: number;
}

interface TurnList extends PlanList {
  turns: SelectionTurn[];
  students?: { id: number; code: string }[];
}

export type Turn = SelectionTurn & { studentCode?: string };

export function usePlans() {
  const [turns, setTurns] = useState<Turn[]>([]);
  const [plans, setPlans] = useState<Plan[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [stale, setStale] = useState(false);
  const [busyTurn, setBusyTurn] = useState<number | null>(null);
  const [reload, setReload] = useState(0);
  const { toast } = useFeedback();

  // /turns depends on the school, /plans is local. A delayed response from
  // either must never roll back a successful save, run or cancellation.
  const revision = useRef(0);
  const latestTime = useRef(0);
  const applySnapshot = useCallback((data: PlanList, requestRevision: number) => {
    if (requestRevision !== revision.current || data.server_time < latestTime.current) return;
    latestTime.current = data.server_time;
    setPlans(data.plans.filter((plan) => plan.status !== "cancelled"));
    setStale(false);
  }, []);

  useEffect(() => {
    const controller = new AbortController();
    const { signal } = controller;
    const requestRevision = revision.current;
    setLoading(true);
    setError("");
    api
      .get<TurnList>("api/course-selection/turns", { signal })
      .then((data) => {
        if (signal.aborted) return;
        setTurns(
          data.turns.map((turn) => ({
            ...turn,
            studentCode: data.students?.find((student) => student.id === turn.student_id)?.code,
          })),
        );
        applySnapshot(data, requestRevision);
        if (reload) toast("选课批次已刷新", "success");
      })
      .catch((err) => {
        if (!signal.aborted) setError(errorMessage(err));
      })
      .finally(() => {
        if (!signal.aborted) setLoading(false);
      });
    return () => controller.abort();
  }, [applySnapshot, reload, toast]);

  const loadPlans = useCallback(
    async (signal: AbortSignal) => {
      const requestRevision = revision.current;
      try {
        const data = await api.get<PlanList>("api/course-selection/plans", { signal });
        if (!signal.aborted) applySnapshot(data, requestRevision);
      } catch {
        if (!signal.aborted && requestRevision === revision.current) setStale(true);
      }
    },
    [applySnapshot],
  );

  useEffect(() => {
    const controller = new AbortController();
    const { signal } = controller;
    void loadPlans(signal);
    return () => controller.abort();
  }, [loadPlans, reload]);

  useEffect(() => {
    const controller = new AbortController();
    const { signal } = controller;
    let timer: number;
    function schedule() {
      const delay = planPollDelay(plans);
      if (delay == null || signal.aborted) return;
      timer = window.setTimeout(async () => {
        await loadPlans(signal);
        schedule();
      }, delay);
    }
    schedule();
    return () => {
      controller.abort();
      window.clearTimeout(timer);
    };
  }, [plans, loadPlans]);

  const update = async (turnId: number, action: () => Promise<SelectionPlan | null>, message: string) => {
    if (busyTurn !== null) return false;
    setBusyTurn(turnId);
    try {
      const next = await action();
      revision.current++;
      setPlans((items) => {
        if (!next) return items.filter((item) => item.turn_id !== turnId);
        if (!items.some((item) => item.id === next.id)) return [...items, next];
        return items.map((item) => (item.id === next.id ? next : item));
      });
      toast(message, "success");
      return true;
    } catch (err) {
      toast(errorMessage(err), "error");
      return false;
    } finally {
      setBusyTurn(null);
    }
  };

  return { turns, plans, loading, stale, error, busyTurn, update, refresh: () => setReload((n) => n + 1) };
}
