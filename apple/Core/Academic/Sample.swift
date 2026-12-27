import Foundation

/// 所有示例均随当天滚动，展示完整教学周。样例不使用网络或真实身份。
enum Sample {
    static func notebook(now: Date = .now) -> Notebook {
        let term = SampleTerm.make(now: now)
        var book = Notebook(
            ImportedTerm(term: term, student: Student(name: "示例同学"), semesters: [term.semester]), connection: .demo)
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
                "course_property": "必修", "semester_name": .string(term.semester.name),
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
