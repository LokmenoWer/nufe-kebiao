package wiki.nufe.kebiao.data

import android.content.Context
import java.io.IOException
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import wiki.nufe.kebiao.assist.Community

object CourseSelectionClient {
    class SelectionRejected(message: String) : IOException(message)

    data class Overview(val turns: List<SelectionTurn>, val plans: List<SelectionPlan>)

    fun overview(context: Context): Overview {
        val body = request(context, "/mobile/me/course-selection/turns", "GET")
        val turns = body.optJSONArray("turns")?.let { array ->
            List(array.length()) { SelectionTurn.parse(array.getJSONObject(it)) }
        }.orEmpty()
        return Overview(turns, parsePlans(body))
    }

    fun plans(context: Context): List<SelectionPlan> =
        parsePlans(request(context, "/mobile/me/course-selection/plans", "GET"))

    fun lessons(context: Context, turn: SelectionTurn): SelectionCatalog {
        val body = request(context, "/mobile/me/course-selection/turns/${turn.id}/lessons?student_id=${turn.studentId}", "GET")
        val lessons = body.optJSONArray("lessons")?.let { array ->
            List(array.length()) { SelectionLesson.parse(array.getJSONObject(it)) }
        }.orEmpty()
        return SelectionCatalog(turn, lessons, body.optInt("total"), body.optBoolean("truncated"))
    }

    fun save(context: Context, turn: SelectionTurn, lessonIds: List<Int>): SelectionPlan {
        val ids = JSONArray()
        lessonIds.forEach(ids::put)
        val body = JSONObject().put("student_id", turn.studentId).put("turn_id", turn.id).put("lesson_ids", ids)
        return SelectionPlan.parse(request(context, "/mobile/me/course-selection/plans", "POST", body))
    }

    fun cancel(context: Context, plan: SelectionPlan) {
        request(context, "/mobile/me/course-selection/plans/${plan.id}/cancel", "POST", JSONObject())
    }

    fun run(context: Context, plan: SelectionPlan): SelectionPlan = SelectionPlan.parse(
        request(context, "/mobile/me/course-selection/plans/${plan.id}/run", "POST", JSONObject()),
    )

    private fun parsePlans(body: JSONObject): List<SelectionPlan> =
        body.optJSONArray("plans")?.let { array ->
            List(array.length()) { SelectionPlan.parse(array.getJSONObject(it)) }
        }.orEmpty()

    private fun request(context: Context, path: String, method: String, body: JSONObject? = null): JSONObject {
        val app = context.applicationContext
        if (!Hosting.state(app).hosted) throw SelectionRejected("请先在“我的 → 互助与同步”中开启服务器托管")
        val payload = body?.toString()?.toRequestBody(Community.JSON)
        val builder = Request.Builder().url("${Community.site(app)}$path")
        when (method) {
            "GET" -> builder.get()
            "POST" -> builder.post(payload ?: ByteArray(0).toRequestBody(null))
            else -> throw IllegalArgumentException("Unsupported method")
        }
        Community.http.newCall(Hosting.signed(app, builder).build()).execute().use { response ->
            val reply = runCatching { JSONObject(response.body?.string().orEmpty()) }.getOrDefault(JSONObject())
            if (!response.isSuccessful) {
                throw SelectionRejected(reply.optString("detail").ifEmpty { "抢课请求失败（${response.code}）" })
            }
            return reply
        }
    }
}
