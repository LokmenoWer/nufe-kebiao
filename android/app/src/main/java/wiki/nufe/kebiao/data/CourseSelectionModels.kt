package wiki.nufe.kebiao.data

import org.json.JSONObject

data class SelectionTurn(
    val id: Int,
    val studentId: Int,
    val name: String,
    val startAt: Double,
    val endAt: Double,
    val startText: String,
    val rules: List<String>,
) {
    companion object {
        fun parse(raw: JSONObject) = SelectionTurn(
            id = raw.getInt("id"),
            studentId = raw.getInt("student_id"),
            name = raw.optString("name"),
            startAt = raw.optDouble("start_at"),
            endAt = raw.optDouble("end_at"),
            startText = raw.optString("start_text"),
            rules = raw.optJSONArray("rules")?.let { array -> List(array.length()) { array.optString(it) } }.orEmpty(),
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
    val selected: Boolean,
) {
    companion object {
        fun parse(raw: JSONObject) = SelectionLesson(
            id = raw.getInt("id"),
            code = raw.optString("code"),
            name = raw.optString("name"),
            courseName = raw.optString("course_name"),
            teachers = raw.optJSONArray("teachers")?.let { array -> List(array.length()) { array.optString(it) } }.orEmpty(),
            time = raw.optString("time"),
            campus = raw.optString("campus"),
            limitCount = if (raw.has("limit_count") && !raw.isNull("limit_count")) raw.optInt("limit_count") else null,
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
    val resultText: String,
    val lastError: String,
    val lessons: List<SelectionLesson>,
) {
    companion object {
        fun parse(raw: JSONObject): SelectionPlan {
            val lessons = raw.optJSONArray("lessons")?.let { array ->
                List(array.length()) { SelectionLesson.parse(array.getJSONObject(it)) }
            }.orEmpty()
            return SelectionPlan(
                id = raw.getInt("id"),
                turnId = raw.getInt("turn_id"),
                turnName = raw.optString("turn_name"),
                startAt = raw.optDouble("start_at"),
                endAt = raw.optDouble("end_at"),
                status = raw.optString("status"),
                attempts = raw.optInt("attempts"),
                selectedLessonId = if (raw.isNull("selected_lesson_id")) null else raw.optInt("selected_lesson_id"),
                resultText = raw.optString("result_text"),
                lastError = raw.optString("last_error"),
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
)
