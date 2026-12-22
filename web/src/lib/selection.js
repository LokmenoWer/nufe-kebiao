export const CHOICE_LIMIT = 10;

export function selectionPlanBody(turn, lessonIds, mode, monitorFirst) {
  if (!turn || lessonIds.length < (mode === "race" ? 2 : 1) || lessonIds.length > CHOICE_LIMIT) return null;
  const monitor = mode === "single" && monitorFirst;
  return {
    student_id: turn.student_id, turn_id: turn.id, lesson_ids: lessonIds, mode,
    monitor_first: monitor, auto_drop: monitor,
  };
}

export function pendingLessonIds(plan) {
  return plan.pending_lesson_ids ?? (plan.pending_lesson_id == null ? [] : [plan.pending_lesson_id]);
}

// 在首次开放时也要刷新计划，此时还没有 next_attempt_at。
export function planPollDelay(plans, now = Date.now() / 1000) {
  let delay = Infinity;
  for (const plan of plans) {
    if (plan.status === "running" || plan.status === "monitoring") return 2000;
    if (plan.status === "scheduled" && plan.end_at >= now) {
      delay = Math.min(delay, Math.max(2000, (plan.start_at - now) * 1000));
    }
  }
  return delay === Infinity ? null : Math.min(delay, 2_147_483_647);
}

export function reorderChoiceIds(ids, sourceId, targetId, after, behavior) {
  const result = [...ids];
  const sourceIndex = result.indexOf(sourceId);
  const targetIndex = result.indexOf(targetId);
  if (sourceIndex < 0 || targetIndex < 0 || sourceIndex === targetIndex) return result;
  if (behavior === "swap") {
    [result[sourceIndex], result[targetIndex]] = [result[targetIndex], result[sourceIndex]];
    return result;
  }
  result.splice(sourceIndex, 1);
  const insertionIndex = result.indexOf(targetId);
  result.splice(insertionIndex + (after ? 1 : 0), 0, sourceId);
  return result;
}
