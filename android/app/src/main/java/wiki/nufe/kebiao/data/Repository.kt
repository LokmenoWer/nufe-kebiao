package wiki.nufe.kebiao.data

import android.content.Context
import android.util.AtomicFile
import java.io.File
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import wiki.nufe.kebiao.diag.Diag
import wiki.nufe.kebiao.remind.ExamReminders
import wiki.nufe.kebiao.remind.LiveUpdates
import wiki.nufe.kebiao.sync.AcademicAlerts
import wiki.nufe.kebiao.sync.ChangeAlert
import wiki.nufe.kebiao.sync.LoginAlert

/** 灵动显示（流体云 / 超级岛 / 原子岛 / 实况通知等）自动收起时机。 */
enum class LiveDismissMode(val code: String, val label: String, val desc: String) {
    FIVE_MIN_AFTER_START("5m", "开课 5 分钟后", "课前倒数开课，上课切换为“正在上课”，开课 5 分钟后自动收起"),
    AT_CLASS_START("start", "上课时立即收起", "仅在课前显示倒计时，到点上课即刻收起"),
    UNTIL_CLASS_END("end", "持续展示至下课", "课前倒数开课，课中全程倒数下课，下课时刻自动收起"),
    ;

    companion object {
        fun fromCode(code: String?): LiveDismissMode =
            entries.firstOrNull { it.code == code } ?: FIVE_MIN_AFTER_START
    }
}

enum class WidgetListStyle(val code: String, val label: String, val desc: String) {
    CARDS("cards", "完整卡片", "标题显示课程门数，放不下的卡片自动折叠。"),
    SCROLL("scroll", "上下滚动", "在小组件里上下滑动，查看全部课程卡片。"),
    COMPACT("compact", "紧凑单行", "每行显示上课时间和课名，一屏能看更多课。"),
    ;

    companion object {
        fun fromCode(code: String?): WidgetListStyle = entries.firstOrNull { it.code == code } ?: CARDS
    }
}

data class Snapshot(val payload: Payload, val fetchedAtMs: Long, val offline: Boolean)

class Repository(context: Context) {
    private val app = context.applicationContext
    private val prefs = app.getSharedPreferences("kebiao", Context.MODE_PRIVATE)
    private val timetableFile = AtomicFile(File(app.filesDir, "timetable.enc"))
    private val legacyCache = File(app.filesDir, "widget.json")
    private val session = CasSessionManager(app)

    init {
        if (prefs.contains("widget_url") || prefs.contains("device_id")) {
            prefs.edit().remove("widget_url").remove("device_id").remove("device_clock_offset")
                .remove("link_invalid").remove("widget_opens_app").putBoolean("needs_login", true).apply()
            File(app.filesDir, "profile.enc").delete()
        }
    }

    /** 各 Repository 实例共享登录代数。发起异步读取前记录，写回时与导入、清除互斥。 */
    internal val accountEpoch: Long get() = synchronized(cacheLock) { generation.get() }

    internal fun ifAccountCurrent(epoch: Long, block: () -> Unit): Boolean = synchronized(cacheLock) {
        if (epoch != generation.get()) return false
        block()
        true
    }

    val hasTimetable: Boolean get() = timetableFile.baseFile.exists() || legacyCache.exists()
    val needsLogin: Boolean get() = !session.exists || prefs.getBoolean("needs_login", false)
    val lastError: String? get() = prefs.getString("local_error", null)

    var remindMinutes: Int
        get() = prefs.getInt("remind_minutes", DEFAULT_REMIND_MINUTES)
        set(value) = prefs.edit().putInt("remind_minutes", value).apply()

    var alarmEnabled: Boolean
        get() = prefs.getBoolean("alarm_enabled", remindMinutes > 0)
        set(value) = prefs.edit().putBoolean("alarm_enabled", value).apply()

    var liveUpdateEnabled: Boolean
        get() = prefs.getBoolean("live_update_enabled", true)
        set(value) = prefs.edit().putBoolean("live_update_enabled", value).apply()

    var liveDismissMode: LiveDismissMode
        get() = LiveDismissMode.fromCode(prefs.getString("live_dismiss_mode", null))
        set(value) = prefs.edit().putString("live_dismiss_mode", value.code).apply()

    /** 是否在灵动卡片/岛展开态展示进度条（默认开启；用户可手动切换）。 */
    var liveProgressEnabled: Boolean
        get() = prefs.getBoolean("live_progress_enabled", true)
        set(value) = prefs.edit().putBoolean("live_progress_enabled", value).apply()

    /** 是否启用系统 Chronometer 秒级跳动倒计时（默认关闭，按分钟刷新）。 */
    var liveChronometer: Boolean
        get() = prefs.getBoolean("live_chronometer", false)
        set(value) = prefs.edit().putBoolean("live_chronometer", value).apply()

    /** 首页“今日节奏”表盘用 12 小时制（与真实钟表一致）；false 为 24 小时制整天一圈。 */
    var rhythmClock12h: Boolean
        get() = prefs.getBoolean(KEY_RHYTHM_12H, true)
        set(value) = prefs.edit().putBoolean(KEY_RHYTHM_12H, value).apply()

    /** “学业Hub”默认进入页（"Overview" 为总览页，或对应 AcademicModule.name）。 */
    var defaultAcademicModule: String
        get() = prefs.getString("default_academic_module", "Overview") ?: "Overview"
        set(value) = prefs.edit().putString("default_academic_module", value).apply()

    /** 学业更新通知开关：本学期出分提醒（默认开）。 */
    var academicGradeAlertEnabled: Boolean
        get() = prefs.getBoolean("academic_grade_alert", true)
        set(value) = prefs.edit().putBoolean("academic_grade_alert", value).apply()

    /** 出分通知隐藏具体分数以保护锁屏隐私（默认开）。 */
    var academicGradeAlertHideScore: Boolean
        get() = prefs.getBoolean("academic_grade_alert_hide_score", true)
        set(value) = prefs.edit().putBoolean("academic_grade_alert_hide_score", value).apply()

    /** 学业更新通知开关：排考新增/考场变更提醒（默认开）。 */
    var academicExamAlertEnabled: Boolean
        get() = prefs.getBoolean("academic_exam_alert", true)
        set(value) = prefs.edit().putBoolean("academic_exam_alert", value).apply()

    /** 学业更新通知开关：新选课批次开放提醒（默认开，支持本机查询）。 */
    var academicSelectionAlertEnabled: Boolean
        get() = prefs.getBoolean("academic_selection_alert", true)
        set(value) = prefs.edit().putBoolean("academic_selection_alert", value).apply()

    /** 学业更新通知开关：教务新公告提醒（默认关，低打扰）。 */
    var academicNoticeAlertEnabled: Boolean
        get() = prefs.getBoolean("academic_notice_alert", false)
        set(value) = prefs.edit().putBoolean("academic_notice_alert", value).apply()

    /** 考前提醒总开关（独立于上课提醒，期末停课周仍生效）。 */
    var examReminderEnabled: Boolean
        get() = prefs.getBoolean("exam_reminder_enabled", true)
        set(value) = prefs.edit().putBoolean("exam_reminder_enabled", value).apply()

    /** 考前临场提醒提前量（分钟，默认 45 分钟，支持 1–120 分钟滚轮选择）。 */
    var examRemindLeadMinutes: Int
        get() = prefs.getInt("exam_remind_lead_minutes", DEFAULT_EXAM_REMIND_MINUTES).coerceIn(1, 120)
        set(value) = prefs.edit().putInt("exam_remind_lead_minutes", value.coerceIn(1, 120)).apply()

    /** 考前一天 20:00 晚间汇总预告开关（默认开）。 */
    var examEveReminderEnabled: Boolean
        get() = prefs.getBoolean("exam_eve_reminder_enabled", true)
        set(value) = prefs.edit().putBoolean("exam_eve_reminder_enabled", value).apply()

    /** 首页“大学进度”手动校准的入学年份；null 表示按学号/学期自动推断。 */
    var universityEnrollYear: Int?
        get() = if (prefs.contains("university_enroll_year")) prefs.getInt("university_enroll_year", 0).takeIf { it in 2015..2040 } else null
        set(value) {
            val ed = prefs.edit()
            if (value == null) ed.remove("university_enroll_year") else ed.putInt("university_enroll_year", value)
            ed.apply()
        }

    /** 首页“大学进度”学制年数（默认 4 年，支持 3/4/5 年）。 */
    var universityDurationYears: Int
        get() = prefs.getInt("university_duration_years", 4).coerceIn(3, 5)
        set(value) = prefs.edit().putInt("university_duration_years", value.coerceIn(3, 5)).apply()

    /**
     * 小组件上下课重画用闹钟时钟：部分 ROM 上更准时，但状态栏可能显示闹钟图标。
     * 第一次读取时按当时的上课通知定初值并存下来：开着通知的本来就有闹钟图标，自动打开；
     * 之后两个开关互不影响，关掉上课通知不会连带关掉它。
     */
    var widgetPunctual: Boolean
        get() {
            if (prefs.contains("widget_punctual")) return prefs.getBoolean("widget_punctual", false)
            return alarmEnabled.also { widgetPunctual = it }
        }
        set(value) = prefs.edit().putBoolean("widget_punctual", value).apply()

    var widgetSmallList: Boolean
        get() = prefs.getBoolean("widget_small_list", false)
        set(value) = prefs.edit().putBoolean("widget_small_list", value).apply()

    // 列表样式与开关分开保存，切回单节后仍记住上次选择。
    var widgetListStyle: WidgetListStyle
        get() = WidgetListStyle.fromCode(prefs.getString("widget_list_style", null))
        set(value) = prefs.edit().putString("widget_list_style", value.code).apply()

    private fun stored(): JSONObject? = synchronized(cacheLock) {
        val file = timetableFile.baseFile
        if (!file.exists()) {
            cachedStoredJson = null
            cachedPayload = null
            return null
        }
        val epoch = generation.get()
        val mtime = file.lastModified()
        val len = file.length()
        val currentJson = cachedStoredJson
        if (currentJson != null && cachedEpoch == epoch && cachedFileMtime == mtime && cachedFileLen == len) {
            return currentJson
        }
        try {
            val parsed = JSONObject(String(DeviceKeys.decrypt(timetableFile.readFully(), PURPOSE), Charsets.UTF_8))
            cachedStoredJson = parsed
            cachedEpoch = epoch
            cachedFileMtime = mtime
            cachedFileLen = len
            cachedPayload = null
            parsed
        } catch (_: Exception) {
            cachedStoredJson = null
            cachedPayload = null
            prefs.edit().putBoolean("needs_login", true).putString("local_error", "本地课表无法读取，请重新登录导入").apply()
            null
        }
    }

    fun cached(): Snapshot? {
        val readEpoch = generation.get()
        val data = stored()
        if (data != null) {
            val now = Now.current()
            // 本机会话过期但本站托管那份还好：不催重新登录（双层兜底的意义）
            val status = if (needsLogin && !Hosting.coversForLocal(app)) "needs_rebind" else "ok"
            val payload = synchronized(cacheLock) {
                val epoch = generation.get()
                if (readEpoch != epoch) return null
                val p = cachedPayload
                if (p != null && cachedEpoch == epoch && cachedPayloadDate == now.date &&
                    cachedPayloadStatus == status && kotlin.math.abs(now.ms - cachedPayloadNowMs) < 300_000L
                ) {
                    p.copy(now = TimetableParser.formatNow(now.ms))
                } else {
                    TimetableParser.payload(data, nowMs = now.ms, status = status).also {
                        cachedPayload = it
                        cachedPayloadDate = now.date
                        cachedPayloadStatus = status
                        cachedPayloadNowMs = now.ms
                    }
                }
            }
            return Snapshot(
                payload,
                data.optLong("updated_at") * 1000,
                offline = prefs.getBoolean("local_offline", false),
            )
        }
        return synchronized(cacheLock) {
            if (!legacyCache.exists()) return null
            runCatching {
                Snapshot(Payload.parse(legacyCache.readText()).copy(status = "needs_rebind", delegate = false, pollAfterSeconds = null),
                    legacyCache.lastModified(), offline = true)
            }.getOrNull()
        }
    }

    suspend fun fetch(refresh: Boolean = false): Snapshot? = withContext(Dispatchers.IO) {
        syncMutex.withLock {
            if (needsLogin) {
                hostedFallback(generation.get())
                return@withLock cached().also { it?.let { LoginAlert.update(app, it.payload) } }
            }
            val current = cached()
            if (!refresh && current != null && !current.offline && System.currentTimeMillis() - current.fetchedAtMs < 2 * 60_000L) {
                return@withLock current
            }
            val epoch = generation.get()
            try {
                val jar = try { session.load() } catch (_: Exception) { throw SchoolSessionExpired() }
                val client = LocalFetch(jar, userAgent)
                val previous = stored()
                val timetable = try {
                    client.collect(previous = previous)
                } catch (_: SchoolSessionExpired) {
                    client.collect(client.renewWithTgc(), previous)
                }
                // 下一场考试最多每 7 天随常规课表刷新一次；考试接口失败不影响课表保存。
                val cachedExam = previous?.optJSONObject("next_exam")
                val examDue = System.currentTimeMillis() - prefs.getLong("exam_fetched_at", 0L) >= 7 * 86_400_000L
                val nextExam = if (examDue) {
                    runCatching { AcademicClient(jar, userAgent).nextExam() }
                        .also { prefs.edit().putLong("exam_fetched_at", System.currentTimeMillis()).apply() }
                        .getOrNull()
                } else cachedExam
                if (nextExam != null) timetable.put("next_exam", nextExam)
                // 抓取期间用户可能已“清除本机数据”：代数变了就丢弃这次结果，不复活课表与登录态。
                if (generation.get() != epoch) return@withLock null
                // 后台自动刷新遇到同学期“非空→空”多半是教务未发布或会话半失效，宁可保留旧课表，
                // 让用户在“我的 → 重新登录/重新导入”里主动确认（WebView 导入仍允许显式空表）。
                if (TimetableParser.wouldWipeCurrentSemester(previous, timetable)) {
                    Diag.w("school returned empty timetable for current semester; keeping previous")
                    prefs.edit().putBoolean("local_offline", true)
                        .putString("local_error", "学校本次未返回课程，已保留原课表；如确已结课请重新登录导入。").apply()
                    return@withLock cached()?.copy(offline = true)
                }
                if (!saveTimetable(timetable, epoch)) return@withLock null
                // 保活探针：认证中心干净地拒绝签票（非网络错）说明 CASTGC 已失效，
                // 下次教务会话过期就无法静默续期，主动提示重登（网络/5xx 异常按未知处理，不误判）。
                val keepalive = runCatching { client.touchSso() }.getOrDefault(true)
                if (!keepalive) Diag.w("sso keepalive refused; CASTGC likely expired")
                prefs.edit().putBoolean("needs_login", !keepalive).putBoolean("local_offline", false).remove("local_error").apply()
                syncHosting(epoch)
                cached().also { it?.let { snap ->
                    LoginAlert.update(app, snap.payload)
                    ChangeAlert.update(app, snap.payload)
                } }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: SchoolSessionExpired) {
                prefs.edit().putBoolean("needs_login", true).putBoolean("local_offline", true)
                    .putString("local_error", "学校登录已失效，请重新登录；本地课表仍可离线查看").apply()
                hostedFallback(epoch)
                cached().also { it?.let { LoginAlert.update(app, it.payload) } }
            } catch (error: Exception) {
                Diag.w("local refresh failed: ${error.javaClass.simpleName}")
                val message = when (error) {
                    is SchoolPageException -> error.message
                    is IOException -> "暂时无法连接学校，已保留本地课表"
                    else -> "课表解析失败，已保留本地课表；请尝试重新登录导入"
                }
                prefs.edit().putBoolean("local_offline", true).putString("local_error", message).apply()
                if (hostedFallback(epoch)) cached() else cached()?.copy(offline = true)
            }
        }
    }

    /**
     * 双层兜底之一：本机刷新失败时，若已托管且本站那份比本机新，就用本站的。返回是否换上了本站的课表。
     * 只在 syncMutex 里调用。
     */
    private fun hostedFallback(epoch: Long): Boolean {
        // 只当数据源（本站不存登录态）时，本站那份就是手机自己推上去的，没必要拉回来
        if (!Hosting.state(app).hosted) return false
        val server = try {
            Hosting.pull(app)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            return false
        }
        val previous = stored()
        val fetchedAt = server.optDouble("fetched_at", 0.0).toLong()
        if (fetchedAt <= 0 || (previous != null && fetchedAt <= previous.optLong("updated_at"))) return false
        val timetable = runCatching { TimetableParser.fromServer(server, previous) }.getOrNull() ?: return false
        if (TimetableParser.wouldWipeCurrentSemester(previous, timetable)) return false
        if (!saveTimetable(timetable, epoch)) return false
        Diag.i("timetable updated from hosted server copy")
        prefs.edit().putBoolean("local_offline", false)
            .putString("local_error", "本机未能直连学校，已用 nufe课表 服务器托管的课表更新").apply()
        cached()?.let { ChangeAlert.update(app, it.payload) }
        return true
    }

    /** 双层兜底之二：本机刚刷新成功、而本站那边的登录态坏了，就把本机的新会话再交一次。 */
    private fun syncHosting(epoch: Long) {
        if (accountEpoch != epoch) return
        if (Hosting.active(app) && Hosting.recheckDue(app)) {
            runCatching {
                val server = Hosting.pull(app)
                if (server.optString("status") != "ok") {
                    Hosting.enroll(app, keepSession = true, epoch = epoch)
                    Diag.i("hosting re-enrolled with fresh local session")
                }
            }.onFailure { Diag.w("hosting sync failed: ${it.javaClass.simpleName}") }
        }
        pushIfSource()
    }

    /** 设备数据源：本机课表比上次推送的新就推给本站（iOS 小组件、日历订阅读这份）。失败下次再推。 */
    private fun pushIfSource() {
        if (!Hosting.dataSource(app)) return
        val data = stored() ?: return
        runCatching { if (Hosting.push(app, data)) Diag.i("timetable pushed to server as data source") }
            .onFailure { Diag.w("data source push failed: ${it.javaClass.simpleName}") }
    }

    /** 界面上刚打开数据源 / 刚导入时立刻推一次。 */
    suspend fun pushToServer() = withContext(Dispatchers.IO) { syncMutex.withLock { pushIfSource() } }

    suspend fun importFromWebView(html: String, jar: SchoolCookieJar, agent: String): Snapshot = withContext(Dispatchers.IO) {
        syncMutex.withLock {
            val epoch = generation.get()
            commitImport(LocalFetch(jar, agent).collect(html), jar, agent, epoch)
        }
    }

    suspend fun importPageData(html: String, printData: String, detail: String?, jar: SchoolCookieJar, agent: String): Snapshot =
        withContext(Dispatchers.IO) {
            syncMutex.withLock {
                val epoch = generation.get()
                val remarks = if (jar.hasSession) {
                    runCatching { LocalFetch(jar, agent).scheduleRemarks(printData) }.getOrDefault(emptyMap())
                } else emptyMap()
                commitImport(TimetableParser.parse(html, printData, detail, scheduleRemarks = remarks), jar, agent, epoch)
            }
        }

    private fun commitImport(timetable: JSONObject, jar: SchoolCookieJar, agent: String, epoch: Long): Snapshot =
        synchronized(cacheLock) {
            val oldCode = stored()?.optJSONObject("student")?.optString("code").orEmpty()
            val newCode = timetable.optJSONObject("student")?.optString("code").orEmpty()
            if (!saveTimetable(timetable, epoch)) throw SchoolPageException("本机数据已清除，请重新登录后再导入")
            // 客户端、选课令牌、后台请求和会话都必须随一次新导入失效。
            cachedEpoch = generation.incrementAndGet()
            clearAcademicData()
            if (oldCode.isBlank() || oldCode != newCode) {
                clearUniversityConfig()
                // 确认换号时先解除原设备绑定，避免新账号托管失败后仍操作旧账号的计划。
                if (oldCode.isNotBlank() && newCode.isNotBlank() && Hosting.active(app)) {
                    Hosting.leaveAndResetAsync(app)
                }
            }
            session.replace(jar.serialize())
            prefs.edit().putString("school_user_agent", agent).putBoolean("needs_login", !jar.hasSession)
                .putBoolean("local_offline", false).remove("local_error").remove("exam_fetched_at")
                .remove("change_alert_at").remove(ChangeAlert.PREF_SIGNATURE).apply()
            LoginAlert.clear(app)
            ChangeAlert.clear(app)
            requireNotNull(cached())
        }

    /** 在缓存锁内复核代数后落盘：clearLocalData 也持这把锁，二者不会交错写回已清除的数据。 */
    private fun saveTimetable(timetable: JSONObject, epoch: Long): Boolean = synchronized(cacheLock) {
        if (generation.get() != epoch) return false
        val bytes = DeviceKeys.encrypt(timetable.toString().toByteArray(Charsets.UTF_8), PURPOSE)
        val output = timetableFile.startWrite()
        try {
            output.write(bytes)
            timetableFile.finishWrite(output)
        } catch (error: Exception) {
            timetableFile.failWrite(output)
            throw error
        }
        legacyCache.delete()
        cachedStoredJson = timetable
        cachedEpoch = epoch
        cachedFileMtime = timetableFile.baseFile.lastModified()
        cachedFileLen = timetableFile.baseFile.length()
        cachedPayload = null
        true
    }

    private val userAgent: String get() = prefs.getString("school_user_agent", null)
        ?: "Mozilla/5.0 (Linux; Android) AppleWebKit/537.36 Chrome/130.0.0.0 Mobile Safari/537.36"

    /** 学习助手只复用本机学校会话；调用方负责在 Dispatchers.IO 中执行实际请求。 */
    suspend fun academicClient(): AcademicClient = withContext(Dispatchers.IO) {
        AcademicClient(session.load(), userAgent)
    }

    suspend fun cachedProfile(): Profile? = withContext(Dispatchers.IO) {
        stored()?.optJSONObject("student")?.let { Profile(StudentInfo.parse(it).takeIf { student -> student.hasData }, null) }
    }

    fun clearLocalData() = synchronized(cacheLock) {
        generation.incrementAndGet()
        cachedStoredJson = null
        cachedPayload = null
        timetableFile.delete()
        legacyCache.delete()
        session.clear()
        File(app.filesDir, "profile.enc").delete()
        prefs.edit().remove("school_user_agent").remove("local_error").remove("local_offline")
            .remove("exam_fetched_at").remove("change_alert_at").remove(ChangeAlert.PREF_SIGNATURE)
            .remove("change_seen").putBoolean("needs_login", true).apply()
        DeviceKeys.reset()
        if (Hosting.active(app)) {
            // 先签最后一次“取消托管”，立即删签名密钥，再把网络请求放到后台线程，不卡清除按钮
            Hosting.leaveAndResetAsync(app)
        } else {
            DeviceKeys.resetSigning()
        }
        LoginAlert.clear(app)
        ChangeAlert.clear(app)
        clearUniversityConfig()
        clearAcademicData()
    }

    private fun clearUniversityConfig() {
        prefs.edit().remove("university_enroll_year").remove("university_duration_years").apply()
    }

    private fun clearAcademicData() {
        AcademicAlerts.clear(app)
        ExamReminders.clear(app)
        LiveUpdates.cancel(app)
        CourseSelectionClient.clearCache(app)
        AcademicHubCache.clear(app)
    }

    companion object {
        private const val PURPOSE = "local-timetable-v1"
        private val cacheLock = Any()
        private const val KEY_RHYTHM_12H = "rhythm_clock_12h"
        private val syncMutex = Mutex()
        private val generation = java.util.concurrent.atomic.AtomicLong()
        private var cachedStoredJson: JSONObject? = null
        private var cachedEpoch: Long = -1L
        private var cachedFileMtime: Long = -1L
        private var cachedFileLen: Long = -1L
        private var cachedPayload: Payload? = null
        private var cachedPayloadDate: String = ""
        private var cachedPayloadStatus: String = ""
        private var cachedPayloadNowMs: Long = 0L
        const val DEFAULT_REMIND_MINUTES = 20
        const val DEFAULT_EXAM_REMIND_MINUTES = 45
    }
}
