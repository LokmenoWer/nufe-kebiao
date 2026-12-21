package wiki.nufe.kebiao.data

import org.json.JSONObject

private fun JSONObject.optText(key: String): String = if (isNull(key)) "" else optString(key)

data class SelectionTurn(
    val id: Int,
    val studentId: Int,
    val name: String,
    val startAt: Double,
    val endAt: Double,
    val startText: String,
    val rules: List<String>,
    val limitCount: Int,
) {
    companion object {
        fun parse(raw: JSONObject) = SelectionTurn(
            id = raw.getInt("id"),
            studentId = raw.getInt("student_id"),
            name = raw.optText("name"),
            startAt = raw.optDouble("start_at"),
            endAt = raw.optDouble("end_at"),
            startText = raw.optText("start_text"),
            rules = raw.optJSONArray("rules")?.let { array -> List(array.length()) { array.optString(it) } }.orEmpty(),
            limitCount = raw.optInt("limit_count", 1).coerceAtLeast(1),
        )
    }
}

data class SelectionTab(
    val id: String,
    val label: String,
) {
    companion object {
        fun parse(raw: JSONObject) = SelectionTab(
            id = raw.optText("id"),
            label = raw.optText("label"),
        )
    }
}

data class SelectionLesson(
    val id: Int,
    val code: String,
    val name: String,
    val courseName: String,
    val teachers: List<String>,
    val time: String,
    val campus: String,
    val limitCount: Int?,
    val selectedCount: Int? = null,
    val selected: Boolean,
) {
    companion object {
        fun parse(raw: JSONObject) = SelectionLesson(
            id = raw.getInt("id"),
            code = raw.optText("code"),
            name = raw.optText("name"),
            courseName = raw.optText("course_name"),
            teachers = raw.optJSONArray("teachers")?.let { array -> List(array.length()) { array.optString(it) } }.orEmpty(),
            time = raw.optText("time"),
            campus = raw.optText("campus"),
            limitCount = if (raw.has("limit_count") && !raw.isNull("limit_count")) raw.optInt("limit_count") else null,
            selectedCount = if (raw.has("selected_count") && !raw.isNull("selected_count")) raw.optInt("selected_count") else null,
            selected = raw.optBoolean("selected"),
        )
    }
}

data class SelectionPlan(
    val id: Int,
    val turnId: Int,
    val turnName: String,
    val startAt: Double,
    val endAt: Double,
    val status: String,
    val attempts: Int,
    val selectedLessonId: Int?,
    val selectedLessonIds: List<Int>,
    val mode: String,
    val limitCount: Int?,
    val targetCount: Int,
    val resultText: String,
    val lastError: String,
    val nextAttemptAt: Double?,
    val lessons: List<SelectionLesson>,
) {
    companion object {
        fun parse(raw: JSONObject): SelectionPlan {
            val lessons = raw.optJSONArray("lessons")?.let { array ->
                List(array.length()) { SelectionLesson.parse(array.getJSONObject(it)) }
            }.orEmpty()
            val selectedLessonId = if (raw.isNull("selected_lesson_id")) null else raw.optInt("selected_lesson_id")
            val selectedLessonIds = raw.optJSONArray("selected_lesson_ids")?.let { array ->
                List(array.length()) { array.getInt(it) }
            } ?: listOfNotNull(selectedLessonId)
            return SelectionPlan(
                id = raw.getInt("id"),
                turnId = raw.getInt("turn_id"),
                turnName = raw.optText("turn_name"),
                startAt = raw.optDouble("start_at"),
                endAt = raw.optDouble("end_at"),
                status = raw.optText("status"),
                attempts = raw.optInt("attempts"),
                selectedLessonId = selectedLessonId,
                selectedLessonIds = selectedLessonIds,
                mode = if (raw.optString("mode") == "multiple") "multiple" else "single",
                limitCount = if (raw.has("limit_count") && !raw.isNull("limit_count")) raw.optInt("limit_count") else null,
                targetCount = raw.optInt("target_count", 1).coerceAtLeast(1),
                resultText = raw.optText("result_text"),
                lastError = raw.optText("last_error"),
                nextAttemptAt = if (raw.isNull("next_attempt_at")) null else raw.optDouble("next_attempt_at"),
                lessons = lessons,
            )
        }
    }
}

data class SelectionCatalog(
    val turn: SelectionTurn,
    val lessons: List<SelectionLesson>,
    val total: Int,
    val truncated: Boolean,
    val tabs: List<SelectionTab> = emptyList(),
    val activeScope: String = "",
)
