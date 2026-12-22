/** @typedef {import("../../types").SelectionLesson} Lesson */

/**
 * A missing capacity or enrollment is different from zero free seats.
 * @param {Lesson} lesson
 */
export function seatStatus({ selected_count: taken, limit_count: limit }) {
  if (taken == null || limit == null || limit <= 0) return "unknown";
  return taken >= limit ? "full" : "available";
}

/**
 * Search only the loaded scope. Each word can match a different field.
 * @param {Lesson[]} lessons
 * @param {string} query
 * @param {boolean} availableOnly
 */
export function filterLessons(lessons, query, availableOnly) {
  const words = query.trim().toLowerCase().split(/\s+/).filter(Boolean);
  if (!words.length && !availableOnly) return lessons;
  return lessons.filter((lesson) => {
    if (availableOnly && seatStatus(lesson) !== "available") return false;
    if (!words.length) return true;
    const fields = [
      lesson.name,
      lesson.course_name,
      lesson.code,
      lesson.time,
      lesson.campus,
      ...(lesson.teachers || []),
    ]
      .join(" ")
      .toLowerCase();
    return words.every((word) => fields.includes(word));
  });
}

/**
 * Preserve object identity for unaffected cards during regular polling.
 * @param {Lesson[]} lessons
 * @param {Record<string, number | null>} counts
 */
export function updateCounts(lessons, counts) {
  let changed = false;
  const updated = lessons.map((lesson) => {
    const count = counts[lesson.id];
    if (count === undefined || lesson.selected_count === count) return lesson;
    changed = true;
    return { ...lesson, selected_count: count };
  });
  return changed ? updated : lessons;
}
