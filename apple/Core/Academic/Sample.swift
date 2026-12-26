import Foundation

/// 所有示例均随当天滚动，展示完整教学周。样例不使用网络或真实身份。
enum Sample {
    static func notebook(now: Date = .now) -> Notebook {
        let first = Campus.adding(-7 * 7, to: Campus.monday(now))
        let all = Array(1...17)
        typealias Row = (String, String, String, Int, Int, Int, String, String, UInt32)
        let rows: [Row] = [
            ("高等数学", "陆老师", "德正楼 Z3-117", 1, 1, 2, "08:20", "09:45", 0x2464D7),
            ("大学英语", "何老师", "德业楼 Z4-203", 1, 3, 5, "10:00", "12:15", 0x079483),
            ("宏观经济学", "徐老师", "德济楼 Z2-112", 1, 8, 9, "15:10", "16:35", 0x8253CF),
            ("线性代数", "王老师", "德正楼 Z3-106", 2, 3, 4, "10:00", "11:25", 0xD66D2A),
            ("统计学", "陈老师", "德业楼 Z4-108", 2, 6, 7, "13:30", "14:55", 0x137FAD),
            ("中国近现代史纲要", "林老师", "德济楼 Z2-115", 2, 11, 12, "18:30", "20:00", 0xC44F79),
            ("高等数学", "陆老师", "德正楼 Z3-117", 3, 1, 2, "08:20", "09:45", 0x2464D7),
            ("程序设计基础", "李老师", "实验楼 JB404", 3, 6, 8, "13:30", "15:50", 0xA74A91),
            ("大学体育", "庞老师", "西苑体育馆", 3, 9, 10, "15:55", "17:25", 0x498B43),
            ("宏观经济学", "徐老师", "德济楼 Z2-112", 4, 1, 2, "08:20", "09:45", 0x8253CF),
            ("大学英语", "何老师", "德业楼 Z4-203", 4, 3, 5, "10:00", "12:15", 0x079483),
            ("统计学", "陈老师", "德业楼 Z4-108", 4, 8, 9, "15:10", "16:35", 0x137FAD),
            ("线性代数", "王老师", "德正楼 Z3-106", 5, 3, 4, "10:00", "11:25", 0xD66D2A),
            ("高等数学", "陆老师", "德正楼 Z3-117", 5, 6, 7, "13:30", "14:55", 0x2464D7),
            ("大学英语", "何老师", "德业楼 Z4-203", 6, 1, 2, "08:20", "09:45", 0x079483),
            ("统计学", "陈老师", "德业楼 Z4-108", 6, 6, 7, "13:30", "14:55", 0x137FAD),
            ("宏观经济学", "徐老师", "德济楼 Z2-112", 6, 8, 9, "15:10", "16:35", 0x8253CF),
            ("程序设计基础", "李老师", "实验楼 JB404", 6, 11, 12, "18:30", "20:00", 0xA74A91),
            ("财务管理", "胡老师", "德正楼 Z3-206", 7, 3, 4, "10:00", "11:25", 0xB07825),
            ("大学体育", "庞老师", "西苑体育馆", 7, 8, 9, "15:10", "16:35", 0x498B43),
        ]
        let courses = rows.map { name, teacher, room, day, first, last, start, end, color in
            Course(
                name: name, teachers: teacher, room: room, campus: "仙林校区", weekday: day,
                weeks: day > 5 ? [8, 10, 12] : all, startUnit: first, endUnit: last,
                startMinute: Campus.minute(start), endMinute: Campus.minute(end), credits: first == 3 ? "3" : "2",
                remark: name == "程序设计基础" ? "上机课，请携带校园卡。" : "", tint: color)
        }
        let year = Campus.calendar.component(.year, from: now)
        let fall = Campus.calendar.component(.month, from: now) >= 8
        let startYear = fall ? year : year - 1
        let semester = Semester(id: 1, name: "\(startYear)-\(startYear + 1)-\(fall ? 1 : 2)")
        let term = Term(semester: semester, firstMonday: first, weeks: 18, courses: courses, updated: now)
        var book = Notebook(
            ImportedTerm(term: term, student: Student(name: "示例同学"), semesters: [semester]), connection: .demo)
        book.assignments = [
            Assignment(title: "提交统计学实验报告", due: Campus.at(21 * 60, on: now), note: "附上数据表和分析图。"),
            Assignment(title: "复习线性代数第三章", due: Campus.at(19 * 60, on: Campus.adding(1, to: now))),
        ]
        book.exams = [
            Exam(
                id: "sample-1", name: "线性代数", start: Campus.at(540, on: Campus.adding(3, to: now)),
                end: Campus.at(660, on: Campus.adding(3, to: now)), room: "德正楼 Z3-117", seat: "18", kind: "期中考试"),
            Exam(
                id: "sample-2", name: "统计学", start: Campus.at(840, on: Campus.adding(8, to: now)),
                end: Campus.at(960, on: Campus.adding(8, to: now)), room: "德业楼 Z4-118", seat: "24", kind: "期中考试"),
        ]
        let grades: [JSON] = ["高等数学", "大学英语", "统计学", "宏观经济学", "大学体育"].enumerated().map { i, name in
            let score = [93, 88, 84, 91, 86][i]
            return [
                "course_name": .string(name), "published": true, "passed": true, "grade": .int(score),
                "course_code": .string("DEMO0\(i + 1)"), "credits": .int([4, 2, 3, 3, 1][i]),
                "course_property": "必修", "semester_name": .string(semester.name),
                "grade_point": .number(Double(score - 50) / 10),
            ]
        }
        book.cache["grades.1"] = AcademicCache(
            value: ["grades": .array(grades), "stats": AcademicParser.gradeStats(grades)], date: now)
        let modules: [JSON] = [
            [
                "name": "学科基础课",
                "courses": .array(
                    grades.map {
                        [
                            "name": $0["course_name"], "credits": $0["credits"], "code": $0["course_code"],
                            "grade": $0["grade"], "result": "PASSED",
                        ]
                    }),
            ],
            [
                "name": "专业必修课",
                "courses": [
                    ["name": "财务管理", "code": "DEMO06", "credits": 3, "result": "TAKING"],
                    ["name": "金融学", "code": "DEMO07", "credits": 3, "result": "UNREPAIRED"],
                ],
            ],
        ]
        book.cache["program-completion"] = AcademicCache(
            value: [
                "summary": ["passedCredits": 13, "inCredits": 3, "requiredCredits": 19], "modules": .array(modules),
            ], date: now)
        book.cache["notices"] = AcademicCache(
            value: [
                "notices": [
                    [
                        "title": "关于本学期考试安排的通知", "send_time": .string(Campus.stamp(now)), "read": false,
                        "content": "请在考试安排中查看考试时间、考场和座位号。此通知仅用于离线体验。",
                    ]
                ]
            ], date: now)
        return book
    }
}
