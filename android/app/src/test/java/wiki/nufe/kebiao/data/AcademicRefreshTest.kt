package wiki.nufe.kebiao.data

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import wiki.nufe.kebiao.data.AcademicHubCache.Section
import wiki.nufe.kebiao.data.AcademicHubCache.Snapshot

class AcademicRefreshTest {
    @Test fun laterDetailWinsEvenIfAPrefetchFinishesLast() {
        fun section(title: String, timestamp: Long) = Section(AcademicResult(listOf(AcademicEntry(title))), timestamp)
        val before = Snapshot(grades = section("旧成绩", 1), notices = section("原公告", 2))
        val current = before.copy(grades = section("刚查到的成绩", 9))
        val fetched = Snapshot(grades = section("迟到的成绩", 10), program = section("培养方案", 10))
        val merged = AcademicPrefetcher.merge(before, current, fetched)
        assertSame(current.grades, merged.grades)
        assertSame(before.notices, merged.notices)
        assertSame(fetched.program, merged.program)
        assertNull(merged.exams)
    }

    @Test fun creditGapsNeverBecomeOfficialRequirements() {
        fun summary(failed: Double, missing: Double, required: Double = 0.0): ProgramSummary {
            val model = JSONObject("""{
              "completionSummary":{"passedCredits":20,"failedCredits":$failed,"requiredCredits":$required},
              "incompletePreviewModule":{"failedCredits":$missing}
            }""")
            return requireNotNull(parseProgram(model).programSummary)
        }
        assertEquals(0f, summary(0.0, 0.0).passedRatio, 0f)
        assertEquals(0f, summary(3.0, 10.0).passedRatio, 0f)
        val estimated = summary(5.0, 5.0)
        assertTrue(estimated.estimated)
        assertEquals(0.8f, estimated.passedRatio, 0.0001f)
        assertEquals(0.0, estimated.requiredCredits, 0.0)
        val explicit = summary(5.0, 5.0, 80.0)
        assertFalse(explicit.estimated)
        assertEquals(0.25f, explicit.passedRatio, 0.0001f)
        val persisted = Snapshot(program = Section(AcademicResult(emptyList(), programSummary = estimated), 42L))
        val restored = AcademicHubCache.fromJson(AcademicHubCache.toJson(persisted))
        assertEquals(estimated, restored.program?.result?.programSummary)
    }

    @Test fun nestedTakingCreditsAndRecognitionsAreCountedOnce() {
        val model = JSONObject("""
            {"completionSummary":{"inCredits":0,"requiredCredits":100},
              "moduleList":[{"nameZh":"通识",
                "teachers":[{"nameZh":"任课教师"}],
                "specialGroups":[{"nameZh":"方向","courseList":[
                  {"id":1,"nameZh":"课程一","credits":0.25,"finalResultType":{"${'$'}name":"null"},"resultType":{"${'$'}name":"TAKING"}},
                  {"id":2,"nameZh":"课程二","credits":2,"resultType":{"${'$'}name":"RECOGNIZED"}},
                  {"id":3,"nameZh":"课程三","credits":1,"resultType":{"${'$'}name":"EXEMPT"}},
                  {"id":4,"nameZh":"课程四","credits":-4,"resultType":{"${'$'}name":"TAKING"}},
                  {"id":5,"nameZh":"课程五","resultType":{"${'$'}name":"UNKNOWN"}}
                ]}],
                "allCourseList":[{"id":1,"nameZh":"课程一","credits":0.25,"resultType":{"${'$'}name":"TAKING"}}]
              }]}
        """)
        val result = parseProgram(model)
        val summary = requireNotNull(result.programSummary)
        assertEquals(5, result.items.size)
        assertEquals(2, summary.passedCount)
        assertEquals(2, summary.takingCount)
        assertEquals(0, summary.unrepairedCount)
        assertEquals(0.25, summary.inProgressCredits, 0.0)
        assertTrue(result.groups.single().subtitle.contains("在修 0.25 学分"))
        assertEquals("通识 · 方向", result.items.first().subtitle)
        assertEquals("状态待确认", result.items.last().badge)
    }

    @Test fun ambiguousNamesNeverBorrowAnotherModulesTarget() {
        val model = JSONObject("""
           {"incompletePreviewModule":{"childrenModuleList":[{"nameZh":"同名","failedCredits":5}]},
            "moduleList":[{"nameZh":"同名","passedCredits":2},{"nameZh":"同名","passedCredits":3}]}
        """)
        assertEquals(listOf("已修 2 学分", "已修 3 学分"), parseProgram(model).groups.map { it.subtitle })
    }

    @Test fun catalogKeyPartitionsOnUserModeScopeAndTurnAndNeverIncludesRawIds() {
        val turn = SelectionTurn(17, 123456789, "测试", 0.0, 0.0, "", emptyList(), 1)
        val key = SelectionCatalogCache.key(turn, null, true)
        val keys = setOf(
            key,
            SelectionCatalogCache.key(turn.copy(id = 9), null, true),
            SelectionCatalogCache.key(turn.copy(studentId = 123456780), null, true),
            SelectionCatalogCache.key(turn, "public", true),
            SelectionCatalogCache.key(turn, null, false),
        )
        assertEquals(5, keys.size)
        assertTrue(keys.all { it.matches(Regex("[A-Za-z0-9_-]{43}")) && !it.contains("12345678") })
        assertEquals(key, SelectionCatalogCache.key(turn, "", true))
        val ttl = CourseSelectionClient.MAX_STALE_CATALOG_MS
        assertTrue(CourseSelectionClient.isWithin(123, 123 + ttl - 1, ttl))
        assertFalse(CourseSelectionClient.isWithin(123, 123 + ttl, ttl))
        assertFalse(CourseSelectionClient.isWithin(123, 122, ttl))
    }
}
