package wiki.nufe.kebiao.data

import java.math.BigDecimal
import org.json.JSONArray
import org.json.JSONObject
import wiki.nufe.kebiao.data.AcademicClient.Companion.programResult
import wiki.nufe.kebiao.data.AcademicClient.Companion.programStatusLabel
import wiki.nufe.kebiao.data.AcademicClient.Companion.programTerm

private const val MAX_MODULE_DEPTH = 24

internal fun formatAcademicCredit(value: Double): String =
    if (value.isFinite()) BigDecimal.valueOf(value).stripTrailingZeros().toPlainString() else "—"

private fun JSONObject.credits(key: String): Double? =
    optDouble(key, Double.NaN).takeIf { it.isFinite() && it >= 0.0 }

private fun JSONObject.takingCredits(): Double? =
    listOf("inCredits", "takingCredits").firstNotNullOfOrNull { credits(it)?.takeIf { n -> n > 0.0 } }

/** 先取子模块，再加上父模块未列在子项中的课程，保留教务顺序。 */
internal fun parseProgram(model: JSONObject): AcademicResult {
    fun JSONObject.cleanOpt(key: String): String =
        if (isNull(key)) "" else optString(key).trim().let { if (it.equals("null", ignoreCase = true)) "" else it }
    val incompleteCreditsByModule = mutableMapOf<String, MutableList<Double>>()
    val incompleteRoot = model.optJSONObject("incompletePreviewModule")
    val moduleKnownKeys = listOf(
        "children", "childrenModuleList", "childModuleList", "subModuleList",
        "subModules", "childrenModules", "childrenList", "childModules", "childList", "moduleList",
    )
    val courseKnownKeys = listOf("allCourseList", "courseList", "planCourseList", "requireCourseList", "moduleCourseList")
    val skipChildKeys = (courseKnownKeys + listOf("substituteCourses", "rules")).toSet()
    val moduleMarkerKeys = courseKnownKeys + moduleKnownKeys +
        listOf("passedCredits", "requireCredits", "requiredCredits", "failedCredits")
    fun childModulesOf(node: JSONObject): List<JSONObject> {
        for (key in moduleKnownKeys) {
            val arr = node.optJSONArray(key)
            if (arr != null && arr.length() > 0) {
                val list = List(arr.length()) { arr.optJSONObject(it) }.filterNotNull()
                if (list.isNotEmpty()) return list
            }
        }
        val keys = node.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            if (key in skipChildKeys) continue
            val arr = node.optJSONArray(key) ?: continue
            if (arr.length() == 0) continue
            val modules = List(arr.length()) { arr.optJSONObject(it) }.filterNotNull().filter { item ->
                item.cleanOpt("nameZh").isNotEmpty() && moduleMarkerKeys.any { item.has(it) }
            }
            if (modules.isNotEmpty()) return modules
        }
        return emptyList()
    }
    fun coursesOf(node: JSONObject): List<JSONObject> {
        for (key in courseKnownKeys) {
            val arr = node.optJSONArray(key) ?: continue
            if (arr.length() > 0) {
                val list = List(arr.length()) { arr.optJSONObject(it) }.filterNotNull()
                if (list.isNotEmpty()) return list
            }
        }
        return emptyList()
    }

    fun collectIncomplete(node: JSONObject, depth: Int) {
        if (depth > MAX_MODULE_DEPTH) return
        val name = node.cleanOpt("nameZh")
        if (name.isNotEmpty() && depth > 0) {
            node.credits("failedCredits")?.let { incompleteCreditsByModule.getOrPut(name) { mutableListOf() }.add(it) }
        }
        childModulesOf(node).forEach { collectIncomplete(it, depth + 1) }
    }
    incompleteRoot?.let { collectIncomplete(it, 0) }

    val items = mutableListOf<AcademicEntry>()
    val moduleGroups = mutableListOf<AcademicGroup>()
    val counts = mutableMapOf("PASSED" to 0, "TAKING" to 0, "FAILED" to 0, "UNREPAIRED" to 0)
    val modules = model.optJSONArray("moduleList") ?: JSONArray()
    val moduleNameCounts = (0 until modules.length()).map { modules.optJSONObject(it)?.cleanOpt("nameZh") }
        .groupingBy { it }.eachCount()
    val countedTaking = mutableSetOf<String>()
    var takingCredits = 0.0
    fun courseKey(course: JSONObject): String {
        val id = course.optLong("id", 0)
        return if (id > 0) "id:$id" else "${course.cleanOpt("code")}|${course.cleanOpt("nameZh")}"
    }
    for (i in 0 until modules.length()) {
        val module = modules.optJSONObject(i) ?: continue
        val moduleName = module.cleanOpt("nameZh").ifBlank { "其他课程" }
        val seenKeys = mutableSetOf<String>()
        val collectedCourses = mutableListOf<Pair<String, JSONObject>>()
        fun collectCourses(node: JSONObject, subName: String, depth: Int = 0) {
            if (depth > MAX_MODULE_DEPTH) return
            for (child in childModulesOf(node)) {
                val childName = child.cleanOpt("nameZh").ifBlank { subName }
                collectCourses(child, childName, depth + 1)
            }
            for (course in coursesOf(node)) {
                if (seenKeys.add(courseKey(course))) {
                    collectedCourses += subName to course
                }
            }
        }
        collectCourses(module, "")

        val groupItems = mutableListOf<AcademicEntry>()
        var modPassed = 0
        var modTaking = 0
        var modPassedCredits = 0.0
        var modTakingCredits = 0.0
        for ((subName, course) in collectedCourses) {
            val result = programResult(course)
            val isDone = result in setOf("PASSED", "RECOGNIZED", "SKIP", "EXEMPT")
            val status = if (isDone) "PASSED" else result
            counts[status]?.let { counts[status] = it + 1 }
            val courseName = course.cleanOpt("nameZh").ifBlank { course.cleanOpt("code").ifBlank { "未命名课程" } }
            val code = course.cleanOpt("code")
            val creditsVal = course.credits("credits")
            val gradeStr = course.cleanOpt("gradeStr")
            val termText = programTerm(course.cleanOpt("termsContent"))
            val statusLabel = programStatusLabel(result)
            val effectiveSub = subName.ifBlank {
                listOf("subModuleName", "moduleName", "courseTypeName")
                    .map { course.cleanOpt(it) }
                    .firstOrNull { it.isNotEmpty() && it != moduleName }
                    .orEmpty()
            }
            val subtitle = if (effectiveSub.isNotEmpty() && effectiveSub != moduleName) {
                listOf(moduleName, effectiveSub, code).filter(String::isNotBlank).joinToString(" · ")
            } else {
                listOf(moduleName, code).filter(String::isNotBlank).joinToString(" · ")
            }
            val detail = buildList {
                creditsVal?.let { add("${formatAcademicCredit(it)} 学分") }
                add(if (gradeStr.isNotEmpty()) "成绩：$gradeStr" else "成绩：未出成绩")
                if (termText.isNotBlank()) add(termText)
            }.joinToString(" · ")
            val entry = AcademicEntry(
                title = courseName,
                subtitle = subtitle,
                detail = detail,
                badge = statusLabel,
                finished = isDone,
            )
            items += entry
            groupItems += entry
            if (isDone) {
                modPassed++
                modPassedCredits += creditsVal ?: 0.0
            } else if (result == "TAKING") {
                modTaking++
                modTakingCredits += creditsVal ?: 0.0
                if (countedTaking.add(courseKey(course))) takingCredits += creditsVal ?: 0.0
            }
        }
        val explicitModReq = listOf("requireCredits", "requiredCredits", "planCredits", "minCredits", "requireCredit")
            .map { module.optDouble(it, Double.NaN) }
            .firstOrNull { it.isFinite() && it > 0.0 }
        val rawPassed = module.credits("passedCredits")
        val rawRecognized = module.credits("recognizedCredits") ?: 0.0
        val rawSkip = module.credits("skipCredits") ?: 0.0
        val rawTaking = module.takingCredits()
        val effectivePassedCredits = when {
            rawPassed != null && explicitModReq != null && rawPassed + rawRecognized + rawSkip > explicitModReq && rawPassed <= explicitModReq -> rawPassed
            rawPassed != null -> rawPassed + rawRecognized + rawSkip
            else -> maxOf(modPassedCredits, rawRecognized + rawSkip)
        }
        val effectiveTakingCredits = rawTaking ?: modTakingCredits
        if (modTaking == 0 && rawTaking != null) takingCredits += rawTaking
        // 同名或未列出的模块没有唯一对应关系，不能反推出该模块已经修满。
        val modRemaining = incompleteCreditsByModule[moduleName]?.singleOrNull()?.takeIf {
            moduleNameCounts[moduleName] == 1 && it > 0.0
        }
        val modRequired = explicitModReq ?: modRemaining?.let { effectivePassedCredits + it }
        if (groupItems.isNotEmpty() || modRequired != null || effectivePassedCredits > 0.0 || effectiveTakingCredits > 0.0 || childModulesOf(module).isNotEmpty()) {
            val groupSubtitle = buildString {
                if (modRequired != null && modRequired > 0.0) {
                    append("已修 ${formatAcademicCredit(effectivePassedCredits)}/${formatAcademicCredit(modRequired)} 学分")
                    if (explicitModReq == null) append("（估算）")
                } else {
                    append("已修 ${formatAcademicCredit(effectivePassedCredits)} 学分")
                }
                if (effectiveTakingCredits > 0.0) append(" · 在修 ${formatAcademicCredit(effectiveTakingCredits)} 学分")
                if (groupItems.isNotEmpty()) append(" · 已过 $modPassed 门")
            }
            moduleGroups += AcademicGroup(
                title = moduleName,
                subtitle = groupSubtitle,
                items = groupItems,
                isCurrent = modTaking > 0 || effectiveTakingCredits > 0.0,
            )
        }
    }
    val summary = model.optJSONObject("completionSummary") ?: JSONObject()
    val earnedCredits = listOf("passedCredits", "recognizedCredits", "skipCredits").sumOf { summary.credits(it) ?: 0.0 }
    val inProg = summary.takingCredits() ?: takingCredits
    val explicitRequired = listOf("requireCredits", "requiredCredits", "planCredits", "totalCredits")
        .firstNotNullOfOrNull { key -> summary.credits(key)?.takeIf { it > 0.0 } }
    // failedCredits 单独出现可能表示未通过学分。仅当未完成树的根节点印证正数缺口时显示估算。
    val gap = summary.credits("failedCredits")?.takeIf {
        explicitRequired == null && it > 0.0 && it == incompleteRoot?.credits("failedCredits") &&
            summary.credits("passedCredits") != null
    }
    val progSummary = ProgramSummary(
        passedCredits = earnedCredits,
        inProgressCredits = inProg,
        requiredCredits = explicitRequired ?: 0.0,
        estimatedRequiredCredits = gap?.let { earnedCredits + it },
        passedCount = counts["PASSED"] ?: 0,
        takingCount = counts["TAKING"] ?: 0,
        failedCount = counts["FAILED"] ?: 0,
        unrepairedCount = counts["UNREPAIRED"] ?: 0,
    )
    val text = "已完成 ${progSummary.passedCount} 门 · 未通过 ${progSummary.failedCount} 门\n在修 ${progSummary.takingCount} 门 · 未修 ${progSummary.unrepairedCount} 门\n已完成学分 ${formatAcademicCredit(earnedCredits)} · 在修学分 ${formatAcademicCredit(inProg)}"
    return AcademicResult(items, text, groups = moduleGroups, programSummary = progSummary)
}
