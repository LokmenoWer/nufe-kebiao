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
