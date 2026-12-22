import { AlertCircle, ChevronRight, Laptop, ListChecks, RefreshCw, Wifi, Zap } from "lucide-react";
import { useState, type KeyboardEvent } from "react";
import { api } from "../api";
import { useFeedback } from "../components/Feedback";
import { PageHeading, Spinner } from "../components/UI";
import type { Me, SelectionLesson, SelectionPlan } from "../types";
import { Assistant } from "./selection/Assistant";
import { checkingRaceResult, raceNotice } from "./selection/modes";
import { PlanBuilder, turnKey } from "./selection/PlanBuilder";
import { PlanCard } from "./selection/PlanCard";
import { usePlans } from "./selection/usePlans";

const TABS = [
  { id: "plans", title: "抢课计划", icon: Zap },
  { id: "assistant", title: "本地助手", icon: Laptop },
] as const;

function runMessage(plan: SelectionPlan) {
  if (checkingRaceResult(plan)) return "已有志愿选中，只核对已发出的其他请求，不再提交新志愿。";
  if (plan.mode === "race")
    return "服务器将按列表分批并行提交，确认选中一门后停止新提交。" + raceNotice(plan.limit_count);
  if (plan.mode === "multiple")
    return `将按志愿顺序尝试未选中的课程，达到本批次限选 ${plan.limit_count || plan.target_count || "?"} 门即完成。`;
  return "将按志愿顺序尝试，直到选课成功或批次结束。";
}

export function Selection({ me, onOpenVpn }: { me: Me; onOpenVpn: () => void }) {
  const [tab, setTab] = useState<"plans" | "assistant">("plans");
  const [selectedKey, setSelectedKey] = useState("");
  const [chosen, setChosen] = useState<SelectionLesson[]>([]);
  const { confirm } = useFeedback();
  const data = usePlans();
  const { turns, plans, busyTurn, loading, error, stale, refresh, update } = data;
  const runningCount = plans.filter((plan) =>
    ["scheduled", "running", "monitoring"].includes(plan.status),
  ).length;

  const runPlan = async (plan: SelectionPlan) => {
    const checking = checkingRaceResult(plan);
    if (
      !(await confirm({
        title: checking ? "继续核对选课结果？" : "开始抢课？",
        message: runMessage(plan),
        confirmText: checking ? "继续核对" : "开始抢课",
      }))
    )
      return;
    await update(
      plan.turn_id,
      () => api.post<SelectionPlan>(`api/course-selection/plans/${plan.id}/run`),
      checking ? "正在核对选课结果" : "抢课已开始",
    );
  };

  const cancelPlan = async (plan: SelectionPlan) => {
    const isSuccess = plan.status === "success";
    if (
      !(await confirm(
        isSuccess
          ? {
              title: "移除已完成的选课记录？",
              message:
                "仅清除本站记录，不会影响教务系统中已选课程。如你已在教务系统退选，移除后可重新设置本批次计划。",
              confirmText: "移除记录",
            }
          : {
              title: "取消这个抢课计划？",
              message: `将取消${plan.turn_name ? `“${plan.turn_name}”的` : "这个"}抢课计划，已保存的志愿顺序也会被删除。`,
              confirmText: "取消计划",
              danger: true,
            },
      ))
    )
      return;
    const cancelled = await update(
      plan.turn_id,
      async () => {
        await api.post(`api/course-selection/plans/${plan.id}/cancel`);
        return null;
      },
      isSuccess ? "已移除完成记录" : "计划已取消",
    );
    if (cancelled && turns.some((turn) => turnKey(turn) === selectedKey && turn.id === plan.turn_id)) {
      setChosen([]);
    }
  };

  const navigateTabs = (event: KeyboardEvent<HTMLDivElement>) => {
    const other = tab === "plans" ? "assistant" : "plans";
    const next: Record<string, typeof tab> = {
      Home: "plans",
      End: "assistant",
      ArrowLeft: other,
      ArrowRight: other,
    };
    if (!Object.hasOwn(next, event.key)) return;
    event.preventDefault();
    const id = next[event.key];
    setTab(id);
    document.getElementById(`selection-tab-${id}`)?.focus();
  };

  return (
    <div className="selection-page">
      <PageHeading
        eyebrow="选课管理"
        title="自动抢课"
        description="选择选课批次和抢课模式，按优先顺序安排志愿。"
        actions={
          <button
            className="button secondary"
            aria-label={loading ? "正在刷新批次" : "刷新批次"}
            onClick={refresh}
            disabled={loading}
          >
            {loading ? <Spinner /> : <RefreshCw />}
            <span>刷新批次</span>
          </button>
        }
      />
      <div className="selection-summary">
        <div>
          <span className="summary-icon">
            <Zap />
          </span>
          <p>
            进行中<strong>{runningCount}</strong>
          </p>
        </div>
        <i />
        <div>
          <span className="summary-icon all-plans">
            <ListChecks />
          </span>
          <p>
            全部计划<strong>{plans.length}</strong>
          </p>
        </div>
        <i />
        <button onClick={onOpenVpn} title="网络设置" aria-label="网络设置">
          <span className="summary-icon network">
            <Wifi />
          </span>
          <span>
            当前网络<strong>{me.webvpn?.enabled ? "学校 VPN" : "直接连接"}</strong>
          </span>
          <ChevronRight />
        </button>
      </div>
      <div className="selection-tabs" role="tablist" aria-label="选课管理" onKeyDown={navigateTabs}>
        {TABS.map(({ id, title, icon: Icon }) => (
          <button
            key={id}
            role="tab"
            id={`selection-tab-${id}`}
            aria-controls={`selection-panel-${id}`}
            aria-selected={tab === id}
            tabIndex={tab === id ? 0 : -1}
            onClick={() => setTab(id)}
          >
            <Icon /> {title}
            {id === "plans" && runningCount > 0 && <span>{runningCount}</span>}
          </button>
        ))}
      </div>
      <div
        id="selection-panel-assistant"
        role="tabpanel"
        aria-labelledby="selection-tab-assistant"
        hidden={tab !== "assistant"}
      >
        {tab === "assistant" && <Assistant />}
      </div>
      <div
        id="selection-panel-plans"
        role="tabpanel"
        aria-labelledby="selection-tab-plans"
        hidden={tab !== "plans"}
      >
        {stale && (
          <div className="plan-stale" role="status">
            <AlertCircle />
            计划状态未能更新，请刷新批次后核对。
          </div>
        )}
        {plans.length > 0 && (
          <section className="plan-section">
            <div className="section-title">
              <h2>我的抢课计划</h2>
              <span>{plans.length} 个计划</span>
            </div>
            <div className="plan-list">
              {plans.map((plan) => (
                <PlanCard
                  key={plan.id}
                  plan={plan}
                  busy={busyTurn === plan.turn_id}
                  disabled={busyTurn !== null}
                  onRun={() => runPlan(plan)}
                  onCancel={() => cancelPlan(plan)}
                />
              ))}
            </div>
          </section>
        )}
        {error && (
          <div className="form-error-block" role="alert">
            <AlertCircle />
            <span>{error}</span>
            <button className="button small secondary" onClick={refresh}>
              重试
            </button>
          </div>
        )}
        <PlanBuilder
          data={data}
          visible={tab === "plans"}
          selectedKey={selectedKey}
          onSelect={setSelectedKey}
          chosen={chosen}
          onChoose={setChosen}
        />
      </div>
    </div>
  );
}
