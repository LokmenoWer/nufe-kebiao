import SwiftUI

struct StudyView: View {
    @Environment(AppModel.self) var model
    let book: Notebook

    var body: some View {
        List {
            Section {
                NavigationLink {
                    ExamsView(book: model.notebook ?? book)
                } label: {
                    TimelineView(.everyMinute) { context in
                        let next = book.exams.pending(at: context.date).first
                        StudyRow(
                            symbol: "pencil.and.list.clipboard", color: .orange, name: "考试安排",
                            detail: next.map { [Campus.short($0.start), $0.name, $0.detail].joinedNonempty() }
                                ?? "查看考试或补充考场信息")
                    }
                }
                NavigationLink {
                    TasksView(book: model.notebook ?? book)
                } label: {
                    StudyRow(
                        symbol: "checklist", color: .teal, name: "待办事项",
                        detail: "还有 \(book.assignments.filter { !$0.done }.count) 项待完成")
                }
                Button {
                    model.modal = .semester
                } label: {
                    StudyRow(
                        symbol: "books.vertical.fill", color: .inkBlue, name: "学期总览",
                        detail: [book.current.term.name, "\(book.current.agenda.names.count) 门课"].joinedNonempty())
                }.buttonStyle(.plain)
            }
            if book.supports(.notices) {
                Section("学业记录") {
                    NavigationLink {
                        GradesView(book: book)
                    } label: {
                        let grades = model.cached(.grades(book.selectedID))?.value["grades"].list
                        StudyRow(
                            symbol: "chart.bar.fill", color: .indigo, name: "成绩中心",
                            detail: grades.map { "已发布 \($0.filter { $0["published"].yes }.count) 门 · 查看成绩和学分" }
                                ?? "各学期成绩、加权绩点和成绩明细")
                    }
                    NavigationLink {
                        ProgramView()
                    } label: {
                        let summary = model.cached(.program).map { Graduation($0.value) }
                        StudyRow(
                            symbol: "graduationcap.fill", color: .green, name: "毕业进度",
                            detail: summary.map {
                                "已通过 \($0.knowsEarned ? $0.earned.display : "—") 学分 · 在修 \($0.knowsTaking ? $0.taking.display : "—") 学分"
                            }
                                ?? "查看培养方案和模块修读情况")
                    }
                    NavigationLink {
                        NoticesView()
                    } label: {
                        let rows = model.cached(.notices)?.value["notices"].list
                        StudyRow(
                            symbol: "megaphone.fill", color: .pink, name: "教务通知",
                            detail: rows.map {
                                "\($0.filter { !book.isRead($0) }.count) 条未读 · " + ($0.first?["title"].text ?? "通知列表")
                            }
                                ?? "查看学校发布的通知")
                    }
                    if book.supports(.otherExams) {
                        NavigationLink {
                            OtherExamsView()
                        } label: {
                            Label("等级考试", systemImage: "medal")
                        }
                        NavigationLink {
                            TextbooksView(semester: book.current.term.semester)
                        } label: {
                            Label("我的教材", systemImage: "book.closed")
                        }
                        NavigationLink {
                            StudentInfoView()
                        } label: {
                            Label("学籍信息", systemImage: "person.text.rectangle")
                        }
                    }
                }
            }
            if book.supports(.turns) {
                Section("选课") {
                    NavigationLink {
                        SelectionView()
                    } label: {
                        Label(book.kind == .web ? "选课批次与志愿" : "选课批次与余量", systemImage: "list.number")
                    }
                    if book.supports(.plans) {
                        NavigationLink {
                            PlansView()
                        } label: {
                            Label("我的计划", systemImage: "checklist.checked")
                        }
                    }
                }
            }
            if book.supports(.roomOptions) {
                Section("教务查询 · " + book.current.term.name) {
                    NavigationLink {
                        RoomSearch(semester: book.current.term.semester)
                    } label: {
                        StudyRow(symbol: "door.left.hand.open", color: .blue, name: "教室查询", detail: "按日期、节次和容量找空教室")
                    }
                    NavigationLink {
                        LessonSearch(semester: book.current.term.semester)
                    } label: {
                        StudyRow(symbol: "text.book.closed.fill", color: .orange, name: "全校开课", detail: "检索教学班、余量和时间冲突")
                    }
                    NavigationLink {
                        ClassesView(semester: book.current.term.semester)
                    } label: {
                        StudyRow(symbol: "person.3.fill", color: .teal, name: "班级课表", detail: "收藏行政班，比较共同空闲时段")
                    }
                }
            }
            if book.kind == .manual || book.kind == .file || book.kind == .feed {
                NoteBox(message: "当前课表未连接教务账号。成绩、教务通知和空教室等功能需要学校登录。", symbol: "graduationcap")
            }
        }
        .navigationTitle("学业")
        .refreshable {
            await model.planner.refresh(model)
            await model.updateSummaries(force: true)
        }
    }
}

struct StudyRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var symbol: String
    var color: Color
    var name: String
    var detail: String

    var body: some View {
        HStack(spacing: 14) {
            IconTile(symbol: symbol, color: color, size: 42)
            VStack(alignment: .leading, spacing: 5) {
                Text(name).font(.headline)
                if !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(
                        typeSize.isAccessibilitySize ? nil : 2)
                }
            }
        }
        .interactiveArea().padding(.vertical, 6)
    }
}
