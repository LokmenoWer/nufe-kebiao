package wiki.nufe.kebiao.data

import android.content.Context
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import wiki.nufe.kebiao.remind.ExamReminders

/**
 * App 冷启动 / 回前台时在后台静默预热已过期的选课总览与学业 Hub 模块：
 * - 仅刷新超出各自 TTL 的数据，避免重复打教务接口；
 * - 复用 CourseSelectionClient 的 in-flight 去重；
 * - 静默吞掉网络异常，不弹 Toast 打扰用户。
 */
internal object AcademicPrefetcher {
    private val running = AtomicBoolean(false)

    suspend fun prefetchIfStale(context: Context, repo: Repository) {
        if (repo.needsLogin || !repo.hasTimetable) return
        if (!running.compareAndSet(false, true)) return
        val app = context.applicationContext
        try {
            withContext(Dispatchers.IO) {
                val epoch = repo.accountEpoch
                val snap = AcademicHubCache.load(app)
                CourseSelectionClient.loadDiskOverview(app, epoch)
                val nowMs = System.currentTimeMillis()
                val needSelection = !CourseSelectionClient.isOverviewFresh(nowMs)
                val needProgram = snap.program?.isFresh(AcademicHubCache.TTL_PROGRAM_MS, nowMs) != true
                val needExams = snap.exams?.isFresh(AcademicHubCache.TTL_EXAMS_MS, nowMs) != true
                val needGrades = snap.grades?.isFresh(AcademicHubCache.TTL_GRADES_MS, nowMs) != true
                val needNotices = snap.notices?.isFresh(AcademicHubCache.TTL_NOTICES_MS, nowMs) != true
                if (!needSelection && !needProgram && !needExams && !needGrades && !needNotices) {
                    return@withContext
                }
                coroutineScope {
                    val selectionJob = if (needSelection) async {
                        try {
                            CourseSelectionClient.overview(app, epoch)
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            null
                        }
                    } else null
                    val examsJob = if (needExams) async {
                        try {
                            repo.academicClient().exams()
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            null
                        }
                    } else null
                    val programJob = if (needProgram) async {
                        try {
                            repo.academicClient().program()
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            null
                        }
                    } else null
                    val gradesJob = if (needGrades) async {
                        try {
                            repo.academicClient().latestGrades()
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            null
                        }
                    } else null
                    val noticesJob = if (needNotices) async {
                        try {
                            repo.academicClient().notices()
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            null
                        }
                    } else null

                    selectionJob?.await()
                    val newExams = examsJob?.await()
                    val newProgram = programJob?.await()
                    val newGrades = gradesJob?.await()
                    val newNotices = noticesJob?.await()
                    val ts = System.currentTimeMillis()
                    if (newExams != null || newProgram != null || newGrades != null || newNotices != null) {
                        repo.ifAccountCurrent(epoch) {
                            AcademicHubCache.update(app) { cur ->
                                cur.copy(
                                    exams = newExams?.let { AcademicHubCache.Section(it, ts) } ?: cur.exams,
                                    program = newProgram?.let { AcademicHubCache.Section(it, ts) } ?: cur.program,
                                    grades = newGrades?.let { AcademicHubCache.Section(it, ts) } ?: cur.grades,
                                    notices = newNotices?.let { AcademicHubCache.Section(it, ts) } ?: cur.notices,
                                )
                            }
                            if (newExams != null) ExamReminders.reschedule(app)
                        }
                    }
                }
            }
        } finally {
            running.set(false)
        }
    }
}
