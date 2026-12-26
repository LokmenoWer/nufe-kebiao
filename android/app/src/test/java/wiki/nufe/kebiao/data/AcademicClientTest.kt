package wiki.nufe.kebiao.data

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import wiki.nufe.kebiao.remind.ExamReminders
import wiki.nufe.kebiao.remind.Reminders
import wiki.nufe.kebiao.ui.ExamBadgeTone
import wiki.nufe.kebiao.ui.HubPriorityCard
import wiki.nufe.kebiao.ui.RoomQuickPreset
import wiki.nufe.kebiao.ui.TTL_ROOMS_MS
import wiki.nufe.kebiao.ui.aggregateRoomsByBuilding
import wiki.nufe.kebiao.ui.examDetailCountdown
import wiki.nufe.kebiao.ui.examStatusBadge
import wiki.nufe.kebiao.ui.formatExamDate
import wiki.nufe.kebiao.ui.formatExamTimeRange
import wiki.nufe.kebiao.ui.formatRoomDateLabel
import wiki.nufe.kebiao.ui.formatRoomUnitsLabel
import wiki.nufe.kebiao.ui.gradeBarFraction
import wiki.nufe.kebiao.ui.recentCurrentSemesterGrades
import wiki.nufe.kebiao.ui.remainingRoomSlots
import wiki.nufe.kebiao.ui.resolveHubCardOrder
import wiki.nufe.kebiao.ui.resolveRoomPreset
import wiki.nufe.kebiao.ui.roomDateToUtcMillis
import wiki.nufe.kebiao.ui.utcMillisToRoomDate
import java.time.LocalDate
import java.time.OffsetDateTime
import java.time.ZonedDateTime

class AcademicClientTest {
    @Test
    fun extractsNestedSingleQuotedJsModel() {
        val html = """<script>var model = {'name':'a}b','ok':true,'empty':null,
            'nested':[{'value':'null','enabled':false}]};</script>"""
        val model = JSONObject(AcademicClient.jsObject(html, "model")!!)
        assertEquals("a}b", model.getString("name"))
        assertTrue(model.getBoolean("ok"))
        assertTrue(model.isNull("empty"))
        assertEquals("null", model.getJSONArray("nested").getJSONObject(0).getString("value"))
    }

    @Test
    fun derivesTakingCreditsWhenSchoolSummaryIsZero() {
        val model = JSONObject("""
            {"completionSummary":{"inCredits":0,"takingCredits":0},"moduleList":[
              {"allCourseList":[
                {"code":"A","credits":3,"resultType":{"${'$'}name":"TAKING"}},
                {"code":"B","credits":0.25,"systemResultType":{"${'$'}name":"TAKING"}},
                {"code":"C","credits":10,"finalResultType":{"${'$'}name":"PASSED"}}
              ]}
            ]}
        """)
        assertEquals(3.25, requireNotNull(parseProgram(model).programSummary).inProgressCredits, 0.0001)
    }

    @Test
    fun preservesNonzeroSchoolTakingSummary() {
        val model = JSONObject("""
            {"completionSummary":{"inCredits":0,"takingCredits":6},"moduleList":[
              {"allCourseList":[{"code":"A","credits":3,"resultType":{"${'$'}name":"TAKING"}}]}
            ]}
        """)
        assertEquals(6.0, requireNotNull(parseProgram(model).programSummary).inProgressCredits, 0.0001)
    }

    @Test
    fun translatesProgramStatusesAndTerms() {
        assertEquals("已完成", AcademicClient.programStatusLabel("PASSED"))
        assertEquals("在修", AcademicClient.programStatusLabel("TAKING"))
        assertEquals("未通过", AcademicClient.programStatusLabel("FAILED"))
        assertEquals("未修", AcademicClient.programStatusLabel("UNREPAIRED"))
        assertEquals("状态待确认", AcademicClient.programStatusLabel("NEW_SCHOOL_STATUS"))
        assertEquals("第 5 学期", AcademicClient.programTerm("TERM_5"))
        assertEquals("第 3 学期、第 4 学期", AcademicClient.programTerm("TERM_3,TERM_4"))
        assertEquals("学期待确认", AcademicClient.programTerm("NEW_TERM"))
    }

    @Test
    fun parsesExamFieldsFromRawCellsAndSelectsNextExam() {
        val html = """
            <table id="exams"><tbody>
            <tr data-finished="false"><td><div class="time">2027-01-10 08:40~10:40</div>
              <div><span>仙林校区</span><span>德业楼</span><span>德业楼Z4-101</span></div></td>
              <td><span style="font-weight: bold">测试课程</span><span class="tag-span type2">期末</span></td>
              <td>未开始</td></tr>
            <tr data-finished="true"><td><div class="time">2026-07-01 08:40~10:40</div>
              <div><span>仙林校区</span><span>德业楼</span><span>Z4-102</span></div></td>
              <td><span style="font-weight: bold">历史课程</span><span class="tag-span">补考</span></td>
              <td>已结束</td></tr>
            </tbody></table>
        """.trimIndent()
        val exams = AcademicClient.parseExams(html)
        assertEquals(2, exams.size)
        assertEquals("测试课程", exams[0].course)
        assertEquals("2027-01-10 08:40~10:40", exams[0].time)
        assertEquals("仙林校区", exams[0].campus)
        assertEquals("德业楼", exams[0].building)
        assertEquals("德业楼Z4-101", exams[0].room)
        assertEquals("期末", exams[0].type)
        assertEquals("未开始", exams[0].status)
        assertEquals(false, exams[0].finished)
        assertEquals("历史课程", exams[1].course)
        assertEquals("补考", exams[1].type)
        assertTrue(exams[1].finished)

        val next = AcademicClient.selectNextExam(exams, OffsetDateTime.parse("2026-12-12T12:00:00+08:00"))
        assertEquals("测试课程", next?.getString("course"))
        assertEquals("2027-01-10T08:40:00+08:00", next?.getString("start_at"))
        assertEquals("德业楼Z4-101", next?.getString("room"))
        assertEquals("期末", next?.getString("type"))
        assertNull(AcademicClient.selectNextExam(exams, OffsetDateTime.parse("2028-01-01T00:00:00+08:00")))
    }

    @Test
    fun payloadRetainsNextExam() {
        val exam = JSONObject().put("course", "期末课程").put("start_at", "2099-01-10T08:40:00+08:00")
            .put("end_at", "2099-01-10T10:40:00+08:00").put("time", "2099-01-10 08:40~10:40")
            .put("campus", "仙林校区").put("room", "A101").put("type", "期末")
        val payload = Payload.fromJson(JSONObject().put("next_exam", exam))
        assertEquals("期末课程", payload.nextExam?.course)
        assertEquals("A101", payload.nextExam?.room)
    }

    @Test
    fun legacyExamUsesOnlyTheIndependentExamAlarmPlan() {
        val start = "2099-01-10T08:40:00+08:00"
        val payload = Payload.parse("{}").copy(nextExam = Exam("期末课程", start,
            "2099-01-10T10:40:00+08:00", "2099-01-10 08:40~10:40", "仙林校区", "A101", "期末"))
        val now = OffsetDateTime.parse("2099-01-10T08:00:00+08:00").toInstant().toEpochMilli()
        assertTrue(Reminders.plan(payload, Now(now), 30).isEmpty())
        val items = ExamReminders.plan(null, payload.nextExam, now, 30, includeEve = false)
        assertEquals(1, items.size)
        assertTrue(items[0].title.contains("期末课程"))
        assertEquals(OffsetDateTime.parse("2099-01-10T08:10:00+08:00").toInstant().toEpochMilli(), items[0].atMs)
    }

    @Test
    fun groupsExamHistoryBySemesterAndKeepsUnmatchedRecords() {
        fun exam(course: String, date: String?) = ParsedExam(
            course = course,
            time = date?.let { "$it 08:40~10:40" }.orEmpty(),
            campus = "仙林校区", building = "德业楼", room = "Z4-101", type = "期末",
            status = "已结束", finished = true,
            startAt = date?.let { "${it}T08:40:00+08:00" },
            endAt = date?.let { "${it}T10:40:00+08:00" },
        )
        val ranges = listOf(
            SemesterRange(141, "2025-2026-2", LocalDate.parse("2026-02-23"), LocalDate.parse("2026-07-12")),
            SemesterRange(161, "2026-2027-1", LocalDate.parse("2026-09-07"), LocalDate.parse("2027-01-17")),
        )
        val groups = AcademicClient.groupExams(listOf(
            exam("本学期结束日", "2027-01-17"),
            exam("上学期开始日", "2026-02-23"),
            exam("上学期结束日", "2026-07-12"),
            exam("范围外", "2026-08-01"),
            exam("无日期", null),
        ), ranges)

        assertEquals(listOf("2026-2027-1", "2025-2026-2", "未匹配学期"), groups.map { it.title })
        assertEquals(listOf("本学期结束日"), groups[0].items.map { it.title })
        assertEquals(listOf("上学期开始日", "上学期结束日"), groups[1].items.map { it.title })
        assertEquals(listOf("范围外", "无日期"), groups[2].items.map { it.title })
        assertTrue(groups.all { group -> group.items.all { it.finished } })
        assertEquals("2026-09-07 至 2027-01-17", groups[0].subtitle)
        assertEquals("2026-2027-1", groups[0].items[0].exam?.semester)
        assertEquals("Z4-101", groups[0].items[0].exam?.room)
    }

    @Test
    fun formatsExamBadgesCountdownsAndDateTimeDetails() {
        val pending = AcademicEntry(
            title = "高等数学",
            subtitle = "2027-01-10 08:40~10:40",
            detail = "仙林校区 · 德业楼 · Z4-101",
            badge = "期末",
            finished = false,
            exam = ExamMeta(
                time = "2027-01-10 08:40~10:40",
                campus = "仙林校区",
                building = "德业楼",
                room = "Z4-101",
                type = "期末",
                status = "未开始",
                startAt = "2027-01-10T08:40:00+08:00",
                endAt = "2027-01-10T10:40:00+08:00",
                semester = "2026-2027-1",
            ),
        )
        val badgeSoon = examStatusBadge(pending, OffsetDateTime.parse("2027-01-08T12:00:00+08:00"))
        assertEquals("2 天后", badgeSoon.label)
        assertEquals(ExamBadgeTone.Urgent, badgeSoon.tone)

        val detailCountdown = examDetailCountdown(pending, OffsetDateTime.parse("2027-01-08T06:40:00+08:00"))
        assertEquals("还有 2 天 2 小时", detailCountdown.label)
        assertEquals(ExamBadgeTone.Urgent, detailCountdown.tone)

        val ongoing = examDetailCountdown(pending, OffsetDateTime.parse("2027-01-10T09:40:00+08:00"))
        assertEquals("进行中 · 剩 60 分钟", ongoing.label)
        assertEquals(ExamBadgeTone.Urgent, ongoing.tone)

        val done = examStatusBadge(pending.copy(finished = true), OffsetDateTime.parse("2027-01-08T12:00:00+08:00"))
        assertEquals("已结束", done.label)
        assertEquals(ExamBadgeTone.Finished, done.tone)

        assertEquals("2027-01-10（周日）", formatExamDate(pending.exam?.startAt, pending.subtitle))
        assertEquals("08:40–10:40（120 分钟）", formatExamTimeRange(pending.exam?.startAt, pending.exam?.endAt, pending.subtitle))
    }

    @Test
    fun keepsCurrentSemesterInExamGroupsEvenWhenNoExamsAreScheduledYet() {
        val pastExam = ParsedExam(
            course = "上学期课程",
            time = "2026-06-20 08:40~10:40",
            campus = "仙林校区", building = "德业楼", room = "Z4-101", type = "期末",
            status = "已结束", finished = true,
            startAt = "2026-06-20T08:40:00+08:00",
            endAt = "2026-06-20T10:40:00+08:00",
        )
        val ranges = listOf(
            SemesterRange(121, "2024-2025-1", LocalDate.parse("2024-09-02"), LocalDate.parse("2025-01-12")),
            SemesterRange(141, "2025-2026-2", LocalDate.parse("2026-02-23"), LocalDate.parse("2026-07-12")),
            SemesterRange(161, "2026-2027-1", LocalDate.parse("2026-09-07"), LocalDate.parse("2027-01-17")),
        )
        val groups = AcademicClient.groupExams(listOf(pastExam), ranges, currentSemesterId = 161)

        assertEquals(listOf("2026-2027-1", "2025-2026-2"), groups.map { it.title })
        assertTrue(groups[0].isCurrent)
        assertTrue(groups[0].items.isEmpty())
        assertEquals(false, groups[1].isCurrent)
        assertEquals(listOf("上学期课程"), groups[1].items.map { it.title })
    }

    @Test
    fun resultCacheStoresAndClearsEntries() {
        AcademicClient.clearCache()
        val sample = AcademicResult(listOf(AcademicEntry("数据结构")), summary = "1 门")
        assertNull(AcademicClient.cachedResult("grades:901"))
        AcademicClient.putCachedResult("grades:901", sample)
        assertEquals(sample, AcademicClient.cachedResult("grades:901"))
        AcademicClient.clearCache()
        assertNull(AcademicClient.cachedResult("grades:901"))
    }

    @Test
    fun hubCacheSerializesAndRestoresAllVisualSections() {
        val snap = AcademicHubCache.Snapshot(
            program = AcademicHubCache.Section(
                AcademicResult(
                    items = listOf(AcademicEntry("高数", "通识 · MA101", "4.0 学分", "已完成")),
                    summary = "已完成 1 门",
                    programSummary = ProgramSummary(98.5, 18.0, 160.0, 42, 7, 0, 10),
                ),
                fetchedAtMs = 1_000_000L,
            ),
            grades = AcademicHubCache.Section(
                AcademicResult(
                    items = listOf(AcademicEntry("数据结构", "CS201 · 01", "4.0 学分 · 通过", "93",
                        grade = GradeMeta("CS201", "01", 4.0, "93", 4.3, true, true, "专业课", "考试", true, "2025-2026-2"))),
                    summary = "1 门 · 加权绩点 4.30",
                    semesters = listOf(SemesterOption(901, "2026-2027-1"), SemesterOption(900, "2025-2026-2")),
                    selectedSemesterId = 900,
                    currentSemesterId = 901,
                    weightedGpa = 4.3,
                ),
                fetchedAtMs = 2_000_000L,
            ),
            notices = AcademicHubCache.Section(
                AcademicResult(listOf(AcademicEntry("选课通知", "2026-12-10", "内容", "未读")), "1 条未读", unreadNotices = 1),
                fetchedAtMs = 3_000_000L,
            ),
        )
        val restored = AcademicHubCache.fromJson(AcademicHubCache.toJson(snap))
        assertEquals(98.5, restored.program?.result?.programSummary?.passedCredits ?: 0.0, 0.001)
        assertEquals(160.0, restored.program?.result?.programSummary?.requiredCredits ?: 0.0, 0.001)
        assertEquals(4.3, restored.grades?.result?.weightedGpa ?: 0.0, 0.001)
        assertEquals(900, restored.grades?.result?.selectedSemesterId)
        assertEquals("专业课", restored.grades?.result?.items?.single()?.grade?.courseType)
        assertEquals(1, restored.notices?.result?.unreadNotices)
        val progSection = requireNotNull(restored.program)
        assertTrue(progSection.isFresh(AcademicHubCache.TTL_PROGRAM_MS, 1_000_000L + 3_600_000L))
        assertEquals(false, progSection.isFresh(AcademicHubCache.TTL_PROGRAM_MS, 1_000_000L + AcademicHubCache.TTL_PROGRAM_MS + 1))
    }

    @Test
    fun resolvesRoomPresetsAggregatesBuildingsAndComputesGradeBars() {
        val afternoon = ZonedDateTime.parse("2026-12-15T14:20:00+08:00")
        assertEquals("2026-12-15", resolveRoomPreset(RoomQuickPreset.Now, afternoon).date)
        assertEquals("6,7", resolveRoomPreset(RoomQuickPreset.Now, afternoon).units)
        assertEquals("8,9", resolveRoomPreset(RoomQuickPreset.Next, afternoon).units)
        assertEquals("11,12,13", resolveRoomPreset(RoomQuickPreset.Evening, afternoon).units)

        val evening = ZonedDateTime.parse("2026-12-15T20:49:00+08:00")
        assertEquals("第 11–13 节", resolveRoomPreset(RoomQuickPreset.Now, evening).label)
        assertEquals("明日 第 1–2 节", resolveRoomPreset(RoomQuickPreset.Now, evening.plusMinutes(1)).label)
        val lateNight = ZonedDateTime.parse("2026-12-15T21:30:00+08:00")
        assertEquals("2026-12-16", resolveRoomPreset(RoomQuickPreset.Now, lateNight).date)
        assertEquals("1,2", resolveRoomPreset(RoomQuickPreset.Now, lateNight).units)

        val agg = aggregateRoomsByBuilding(listOf(
            AcademicEntry("Z4-101", "仙林校区 · 德业楼 · 1 层"),
            AcademicEntry("Z4-102", "仙林校区 · 德业楼 · 1 层"),
            AcademicEntry("201", "仙林校区 · 德经楼 · 2 层"),
        ))
        assertEquals(listOf("德业楼" to 2, "德经楼" to 1), agg.map { it.building to it.count })

        val high = AcademicEntry("高数", badge = "95", grade = GradeMeta("M1", "01", 4.0, "95", 4.5, true, true))
        val low = AcademicEntry("线代", badge = "65", grade = GradeMeta("M2", "01", 3.0, "65", 1.5, true, true))
        assertTrue(gradeBarFraction(high) > gradeBarFraction(low))
    }

    @Test
    fun hubPriorityOrderStacksExamsGradesThenFreeRoomsAndFiltersCurrentSemesterGrades() {
        val exam = AcademicEntry("概率论", finished = false)
        val publishedGrade = AcademicEntry(
            "高等数学",
            badge = "92",
            grade = GradeMeta("M1", "01", 4.0, "92", 4.2, passed = true, published = true),
        )
        val unpublishedGrade = AcademicEntry(
            "线性代数",
            badge = "未发布",
            grade = GradeMeta("M2", "01", 3.0, "", null, passed = false, published = false),
        )
        val currentGrades = AcademicResult(
            items = listOf(publishedGrade, unpublishedGrade),
            selectedSemesterId = 161,
            currentSemesterId = 161,
        )
        val fallbackPrevGrades = AcademicResult(
            items = listOf(publishedGrade),
            selectedSemesterId = 141,
            currentSemesterId = 161,
        )
        assertEquals(listOf(publishedGrade), recentCurrentSemesterGrades(currentGrades))
        assertTrue(recentCurrentSemesterGrades(fallbackPrevGrades).isEmpty())

        assertEquals(
            listOf(HubPriorityCard.Exams, HubPriorityCard.RecentGrades, HubPriorityCard.FreeRooms),
            resolveHubCardOrder(listOf(exam), listOf(publishedGrade)),
        )
        assertEquals(
            listOf(HubPriorityCard.Exams, HubPriorityCard.FreeRooms),
            resolveHubCardOrder(listOf(exam), emptyList()),
        )
        assertEquals(
            listOf(HubPriorityCard.RecentGrades, HubPriorityCard.FreeRooms),
            resolveHubCardOrder(emptyList(), listOf(publishedGrade)),
        )
        assertEquals(
            listOf(HubPriorityCard.FreeRooms),
            resolveHubCardOrder(emptyList(), emptyList()),
        )

        AcademicClient.clearCache()
        AcademicClient.putCachedResult("rooms:2:2026-12-15:1,2", AcademicResult(emptyList()), nowMs = 10_000L)
        assertTrue(AcademicClient.isCacheFresh("rooms:2:2026-12-15:1,2", TTL_ROOMS_MS, nowMs = 10_000L + 60_000L))
        assertFalse(AcademicClient.isCacheFresh("rooms:2:2026-12-15:1,2", TTL_ROOMS_MS, nowMs = 10_000L + TTL_ROOMS_MS))
        AcademicClient.clearCache()
    }

    @Test
    fun roomDatePickerRoundTripsUtcMillisWithoutTimezoneShift() {
        val millis = roomDateToUtcMillis("2026-12-15")
        assertEquals("2026-12-15", utcMillisToRoomDate(millis))
        assertEquals("12月15日 周二", formatRoomDateLabel("2026-12-15"))
        assertEquals("1月1日 周五", formatRoomDateLabel("2027-01-01"))
        assertEquals("第 1–2 节", formatRoomUnitsLabel("1,2"))
        assertEquals("第 1–4 节", formatRoomUnitsLabel("1, 2, 3, 4"))
        assertEquals("第 1,3,5 节", formatRoomUnitsLabel("1,3,5"))
        assertEquals("选择节次", formatRoomUnitsLabel(""))

        val afternoon = ZonedDateTime.parse("2026-12-15T13:45:00+08:00")
        assertEquals(
            listOf("6,7", "8,9", "10", "11,12,13"),
            remainingRoomSlots("2026-12-15", afternoon).map { it.units },
        )
        val lateNight = ZonedDateTime.parse("2026-12-15T21:30:00+08:00")
        assertTrue(remainingRoomSlots("2026-12-15", lateNight).isEmpty())
        assertEquals(
            listOf("1,2", "3,4", "5", "6,7", "8,9", "10", "11,12,13"),
            remainingRoomSlots("2026-12-16", afternoon).map { it.units },
        )
    }

    @Test
    fun parsesSemesterOptionsAndRejectsInvalidRanges() {
        val options = TimetableParser.semesterOptions("""
            <select id="other"><option value="9">其他</option></select>
            <select id="allSemesters"><option value="161"> 2026-2027-1 &amp; </option>
            <option value='141'>2025-2026-2</option><option>无编号</option></select>
        """.trimIndent())
        assertEquals(listOf(SemesterOption(161, "2026-2027-1 &"), SemesterOption(141, "2025-2026-2")), options)
        assertNull(AcademicClient.semesterRange(options[0], JSONObject()
            .put("id", 161).put("startDate", "2027-01-17").put("endDate", "2026-09-07")))
    }

    @Test
    fun parsesQuotedNestedIdentityAndKeepsAllSemesterOptions() {
        val identity = AcademicClient.parseIdentity("""
            <script>
            var personId = 123456;
            var currentSemester = {'calendarAssoc': {'id': 1}, 'nested': [{'id': 2}],
              'id': 901, 'name': '2026-2027-1'};
            </script>
            <select id="allSemesters">
              <option value="900">2025-2026-2</option>
              <option selected value="901">2026-2027-1</option>
            </select>
        """.trimIndent())

        assertEquals(123456, identity.personId)
        assertEquals(901, identity.semesterId)
        assertEquals(listOf(SemesterOption(900, "2025-2026-2"), SemesterOption(901, "2026-2027-1")),
            identity.semesters)
    }

    @Test
    fun profileFieldsIgnoreSpacerCellsAndNeverConsumeTheNextLabel() {
        val fields = AcademicClient.profileFields("""
            <table><tr><td></td><td>姓名：</td><td>合成同学</td><td></td>
              <td>学号</td><td>SYNTHETIC-002</td></tr>
            <tr><td>专业方向：</td><td></td><td>年级：</td><td>2026</td></tr>
            <tr><td>性别：</td><td>不下发</td><td>专业：</td><td>合成专业</td></tr></table>
        """.trimIndent())

        assertEquals(listOf("姓名", "学号", "年级", "专业"), fields.map { it.title })
        assertEquals("合成同学", fields[0].subtitle)
        assertEquals("SYNTHETIC-002", fields[1].subtitle)
        assertEquals("2026", fields[2].subtitle)
        assertEquals("合成专业", fields[3].subtitle)
        assertTrue(fields.none { it.title == "专业方向" || it.subtitle == "不下发" })
    }

    @Test
    fun adminclassKeepsLessonsWhenSchoolOmitsClassMetadata() {
        val result = AcademicClient.parseAdminclass(JSONObject("""
            {"adminclass":null,"currentWeek":15,"lessons":[{
              "id":7,"code":"A.01","nameZh":"课程A",
              "scheduleText":{"dateTimePlacePersonText":{"textZh":"1~16周 星期一 1~2节 仙林校区 A101 教师"}},
              "stdCount":42,"limitCount":50
            }]}
        """), 3422, "经济2401")

        assertEquals("经济2401 · 第 15 周 · 1 门", result.summary)
        assertEquals("课程A", result.items[0].title)
        assertEquals("42/50 人", result.items[0].badge)
        assertTrue(result.items[0].detail.contains("仙林校区"))
    }

    @Test
    fun adminclassUsesSelectedNameForEmptyScheduleAndChecksKnownMetadata() {
        // 真实误把课程编号当班级编号时，学校会同时省略 adminclass 和 lessons。
        val empty = AcademicClient.parseAdminclass(JSONObject("""{}"""), 3422, "经济2401")
        assertEquals("经济2401 · 本学期 · 0 门", empty.summary)
        assertTrue(empty.items.isEmpty())

        val wrong = runCatching {
            AcademicClient.parseAdminclass(JSONObject("""{"adminclass":{"id":9999},"lessons":[]}"""),
                3422, "经济2401")
        }.exceptionOrNull()
        assertEquals("学校返回了不同班级", wrong?.message)
    }
}
