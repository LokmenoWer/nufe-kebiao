/**
 * 重叠课程分道（lane）算法：同一列里时间重叠的课并排显示。
 * 按开始时间扫描成簇，簇内贪心占用最早空闲的车道。
 */

export function layoutItems(items) {
  if (!Array.isArray(items) || items.length === 0) return [];

  const sorted = items
    .map((item) => ({ ...item, end: Math.max(Number(item.end) || 0, (Number(item.start) || 0) + 1) }))
    .sort((a, b) => a.start - b.start || b.end - a.end);

  let cluster = [];
  let clusterEnd = -Infinity;

  const flush = () => {
    const laneEnds = [];
    for (const item of cluster) {
      let lane = laneEnds.findIndex((end) => end <= item.start);
      if (lane < 0) {
        lane = laneEnds.length;
        laneEnds.push(0);
      }
      laneEnds[lane] = item.end;
      item.lane = lane;
    }
    for (const item of cluster) item.lanes = Math.max(1, laneEnds.length);
    cluster = [];
  };

  for (const item of sorted) {
    if (cluster.length > 0 && item.start >= clusterEnd) {
      flush();
      clusterEnd = -Infinity;
    }
    cluster.push(item);
    clusterEnd = Math.max(clusterEnd, item.end);
  }
  flush();
  return sorted;
}

/**
 * @param {Array<{start: number, end: number}>} items
 * @param {number} lo
 * @param {number} hi
 * @param {number | null} [now]
 */
export function timeBoundaries(items, lo, hi, now = null) {
  const points = [lo, hi];
  for (const item of items || []) points.push(Number(item.start), Number(item.end));
  for (let minute = Math.ceil(lo / 60) * 60; minute <= hi; minute += 60) points.push(minute);
  if (Number.isFinite(now)) points.push(Number(now));
  return [...new Set(points.filter((minute) => Number.isFinite(minute) && minute >= lo && minute <= hi))].sort((a, b) => a - b);
}

/**
 * 为周视图建立统一的时间坐标。课程太矮时扩展对应时间段，并把后续时间一起后移，
 * 既保留全周相对位置，也让卡片有足够空间直接写下时间、地点与教师。
 */
export function layoutTimeline(items, lo, hi, { ppm = 0.88, minHeight = 38, gap = 5 } = {}) {
  const points = [...new Set([lo, hi, ...(items || []).flatMap((item) => [Number(item.start), Number(item.end)])]
    .filter((minute) => Number.isFinite(minute) && minute >= lo && minute <= hi))].sort((a, b) => a - b);
  const indexOf = new Map(points.map((minute, index) => [minute, index]));
  const offsets = points.map((minute) => (minute - lo) * ppm);
  const edges = points.map(() => []);
  for (let index = 0; index < points.length - 1; index += 1) {
    edges[index].push([index + 1, (points[index + 1] - points[index]) * ppm]);
  }
  for (const item of items || []) {
    const start = Number(item.start);
    const end = Number(item.end);
    if (!indexOf.has(start) || !indexOf.has(end) || end <= start) continue;
    edges[indexOf.get(start)].push([indexOf.get(end), minHeight + gap]);
  }
  for (let from = 0; from < edges.length; from += 1) {
    for (const [to, distance] of edges[from]) offsets[to] = Math.max(offsets[to], offsets[from] + distance);
  }
  const at = (minute) => {
    const value = Math.max(lo, Math.min(hi, Number(minute)));
    if (!Number.isFinite(value)) return 0;
    if (indexOf.has(value)) return offsets[indexOf.get(value)];
    let low = 0;
    let high = points.length - 1;
    while (high - low > 1) {
      const middle = (low + high) >> 1;
      if (points[middle] <= value) low = middle;
      else high = middle;
    }
    const ratio = (value - points[low]) / (points[high] - points[low]);
    return offsets[low] + (offsets[high] - offsets[low]) * ratio;
  };
  return { height: offsets[offsets.length - 1], at };
}
