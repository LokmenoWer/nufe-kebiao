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

    @Volatile var cachedOverview: Overview? = null
    @Volatile var cachedVpn: VpnClient.Status? = null

    fun clearCache() {
        cachedOverview = null
        cachedVpn = null
    }

    fun overview(context: Context): Overview =
        parseOverview(request(context, "/mobile/me/course-selection/turns", "GET"))

    fun plans(context: Context): List<SelectionPlan> =
        parsePlans(request(context, "/mobile/me/course-selection/plans", "GET"))

    fun lessons(context: Context, turn: SelectionTurn, scope: String? = null): SelectionCatalog {
        val scopeQuery = scope?.takeIf { it.isNotBlank() }?.let {
            "&scope=${java.net.URLEncoder.encode(it, "UTF-8")}"
        }.orEmpty()
        return parseCatalog(
            turn,
            request(
                context,
                "/mobile/me/course-selection/turns/${turn.id}/lessons?student_id=${turn.studentId}$scopeQuery",
                "GET",
            ),
        )
    }

    fun save(context: Context, turn: SelectionTurn, lessonIds: List<Int>, mode: String = "single"): SelectionPlan {
        val body = buildSaveBody(turn, lessonIds, mode)
        return SelectionPlan.parse(request(context, "/mobile/me/course-selection/plans", "POST", body))
    }

    fun cancel(context: Context, plan: SelectionPlan) {
        request(context, "/mobile/me/course-selection/plans/${plan.id}/cancel", "POST", JSONObject())
    }

    fun run(context: Context, plan: SelectionPlan): SelectionPlan = SelectionPlan.parse(
        request(context, "/mobile/me/course-selection/plans/${plan.id}/run", "POST", JSONObject()),
    )

    internal fun parseOverview(body: JSONObject): Overview {
        val turns = body.optJSONArray("turns")?.let { array ->
            List(array.length()) { SelectionTurn.parse(array.getJSONObject(it)) }
        }.orEmpty()
        return Overview(turns, parsePlans(body))
    }

    internal fun parseCatalog(turn: SelectionTurn, body: JSONObject): SelectionCatalog {
        val lessons = body.optJSONArray("lessons")?.let { array ->
            List(array.length()) { SelectionLesson.parse(array.getJSONObject(it)) }
        }.orEmpty()
        val tabs = body.optJSONArray("tabs")?.let { array ->
            List(array.length()) { SelectionTab.parse(array.getJSONObject(it)) }
                .filter { it.id.isNotBlank() && it.label.isNotBlank() }
        }.orEmpty()
        val activeScope = if (body.isNull("active_scope")) "" else body.optString("active_scope")
        return SelectionCatalog(
            turn = turn,
            lessons = lessons,
            total = body.optInt("total"),
            truncated = body.optBoolean("truncated"),
            tabs = tabs,
            activeScope = activeScope,
        )
    }

    internal fun buildSaveBody(turn: SelectionTurn, lessonIds: List<Int>, mode: String = "single"): JSONObject {
        val ids = JSONArray()
        lessonIds.forEach(ids::put)
        return JSONObject().put("student_id", turn.studentId).put("turn_id", turn.id).put("lesson_ids", ids)
            .put("mode", if (mode == "multiple") "multiple" else "single")
    }

    internal fun parsePlans(body: JSONObject): List<SelectionPlan> =
        body.optJSONArray("plans")?.let { array ->
            List(array.length()) { SelectionPlan.parse(array.getJSONObject(it)) }
        }.orEmpty()

    private fun request(context: Context, path: String, method: String, body: JSONObject? = null): JSONObject {
        val app = context.applicationContext
        if (!Hosting.state(app).hosted) throw SelectionRejected("请先在“我的 → 设置 → 互助与同步”中开启服务器托管")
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
