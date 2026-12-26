package wiki.nufe.kebiao.data

import android.content.Context
import android.os.SystemClock
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import wiki.nufe.kebiao.data.AcademicHubCache.Section
import wiki.nufe.kebiao.data.AcademicHubCache.Snapshot
import wiki.nufe.kebiao.remind.ExamReminders

/** 冷启动、回前台和学业页共用一次刷新。手动下拉不受后台节流限制。 */
internal object AcademicPrefetcher {
    private val hubGate = Mutex()
    private val prefetchGate = Mutex()
    private var lastEpoch = -1L
    private var lastAttempt = 0L

    private suspend fun <T> optional(block: suspend () -> T): T? = try {
        block()
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        null
    }

    suspend fun prefetchIfStale(context: Context, repo: Repository, epoch: Long) {
        val app = context.applicationContext
        prefetchGate.withLock {
            if (repo.accountEpoch != epoch || repo.needsLogin || !repo.hasTimetable) return
            val now = SystemClock.elapsedRealtime()
            if (lastEpoch == epoch && now - lastAttempt in 0 until 60_000L) return
            lastEpoch = epoch
            lastAttempt = now
            withContext(Dispatchers.IO) {
                val selection = async {
                    optional {
                        val hosted = Hosting.state(app).hosted
                        if (!CourseSelectionClient.isOverviewFresh(hosted)) {
                            CourseSelectionClient.loadDiskOverview(app, epoch)
                        }
                        if (!CourseSelectionClient.isOverviewFresh(hosted) && repo.accountEpoch == epoch) {
                            CourseSelectionClient.overview(app, epoch)
                        }
                    }
                }
                optional { refreshHub(app, repo, epoch, force = false) }
                selection.await()
            }
        }
    }

    // 用户可能在刷新途中已单独打开成绩等子页，保留子页后来取得的值。
    internal fun merge(base: Snapshot, current: Snapshot, fetched: Snapshot): Snapshot {
        fun keep(old: Section?, latest: Section?, value: Section?) =
            if (old === latest && value != null) value else latest
        return Snapshot(
            exams = keep(base.exams, current.exams, fetched.exams),
            grades = keep(base.grades, current.grades, fetched.grades),
            notices = keep(base.notices, current.notices, fetched.notices),
            program = keep(base.program, current.program, fetched.program),
        )
    }

    suspend fun refreshHub(context: Context, repo: Repository, epoch: Long, force: Boolean) {
        val app = context.applicationContext
        withContext(Dispatchers.IO) {
            hubGate.withLock {
                if (repo.accountEpoch != epoch || repo.needsLogin) return@withLock
                val base = AcademicHubCache.load(app)
                val now = System.currentTimeMillis()
                suspend fun fetch(section: Section?, ttl: Long, query: AcademicClient.() -> AcademicResult): Section? {
                    if (!force && section?.isFresh(ttl, now) == true) return null
                    currentCoroutineContext().ensureActive()
                    if (repo.accountEpoch != epoch || repo.needsLogin) return null
                    return optional { Section(repo.academicClient().query(), System.currentTimeMillis()) }
                }

                // 最多并行两项，每项独立处理失败，不阻塞其余模块。
                val fetched = coroutineScope {
                    val study = async {
                        val exams = fetch(base.exams, AcademicHubCache.TTL_EXAMS_MS) { exams() }
                        val program = fetch(base.program, AcademicHubCache.TTL_PROGRAM_MS) { program() }
                        exams to program
                    }
                    val grades = fetch(base.grades, AcademicHubCache.TTL_GRADES_MS) { latestGrades() }
                    val notices = fetch(base.notices, AcademicHubCache.TTL_NOTICES_MS) { notices() }
                    val (exams, program) = study.await()
                    Snapshot(exams = exams, grades = grades, notices = notices, program = program)
                }
                if (fetched == Snapshot()) return@withLock
                currentCoroutineContext().ensureActive()
                repo.ifAccountCurrent(epoch) {
                    val updated = AcademicHubCache.update(app) { merge(base, it, fetched) }
                    if (fetched.exams != null && fetched.exams === updated.exams) ExamReminders.reschedule(app)
                }
            }
        }
    }
}
