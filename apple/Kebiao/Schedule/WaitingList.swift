import SwiftUI

/// 补排即使已被正式课次完全覆盖，也可以从这里核对原稿、迁移备注或删除。
struct LocalSchedules: View {
    @Environment(AppModel.self) private var model
    let agenda: Agenda

    var body: some View {
        let drafts = model.notebook?.books[agenda.term.id]?.additions.filter { $0.waitingSource != nil } ?? []
        if !drafts.isEmpty {
            Section("本机补排 · \(drafts.count) 条") {
                ForEach(drafts) { course in
                    if let week = course.weeks.first {
                        let date = Campus.adding(course.weekday - 1, to: agenda.term.monday(week))
                        let row = Meeting(
                            course: course, day: date, color: agenda.colors[course.name] ?? CourseColors.palette[0])
                        NavigationLink {
                            CourseDetail(meeting: row, agenda: agenda, nested: true)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(course.name).font(.headline)
                                Text(
                                    [Campus.weekdayText(date), course.clock, "第 \(Course.weekText(course.weeks)) 周"]
                                        .joinedNonempty()
                                )
                                .font(.subheadline).foregroundStyle(.secondary)
                                if course.waitingSource?.published(in: agenda.term).isEmpty == false {
                                    Label("教务已排课，请核对", systemImage: "arrow.triangle.2.circlepath")
                                        .foregroundStyle(Color.inkBlue).font(.caption.weight(.semibold))
                                }
                            }
                        }.accessibilityIdentifier("pending.detail")
                    }
                }
            }
        }
    }
}

struct WaitingList: View {
    @Environment(AppModel.self) private var model
    let rows: [UnscheduledCourse]
    let agenda: Agenda
    @Binding var action: WaitingAction?

    var body: some View {
        if !rows.isEmpty {
            Section {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent(row.name, value: row.reason)
                        if !row.details.isEmpty { Text(row.details).font(.footnote).foregroundStyle(.secondary) }
                        HStack(spacing: 22) {
                            Button("本机补排", systemImage: "calendar.badge.plus") {
                                action = WaitingAction(row: row, draft: row.draft(in: agenda.term, on: model.selectedDay))
                            }.accessibilityIdentifier("pending.add")
                            Button("建核对待办", systemImage: "checklist") {
                                action = WaitingAction(row: row)
                            }.accessibilityIdentifier("pending.task")
                        }
                        .font(.subheadline.weight(.medium)).buttonStyle(.borderless).frame(minHeight: 36)
                    }.padding(.vertical, 3)
                    if let id = row.lessonID, id > 0, model.web != nil || model.school != nil {
                        NavigationLink("查看\(row.name)同班同学") { ClassmatesView(semester: agenda.term.id, lesson: id) }
                    }
                }
            } header: {
                Text("时间待定 · \(rows.count) 条")
            } footer: {
                Text("待定记录不进入课表和定时提醒。补排保存后按自建课程处理，可在学期总览与教务安排核对。")
            }
        }
    }
}

struct WaitingAction: Identifiable {
    let id = UUID()
    let row: UnscheduledCourse
    var draft: Course?
}

struct WaitingSheet: View {
    @Environment(AppModel.self) private var model
    let action: WaitingAction
    let agenda: Agenda

    var body: some View {
        NavigationStack {
            if let draft = action.draft {
                CourseEditor(
                    value: nil, agenda: agenda,
                    saved: {
                        model.tab = .schedule
                        model.mode = .day
                        model.modal = nil
                    }, suggestion: draft)
            } else {
                TaskEditor(
                    value: nil, suggestedTitle: "核对\(action.row.name)的上课安排",
                    suggestedNote: [agenda.term.name, action.row.reason, action.row.details].joinedNonempty("\n"),
                    suggestedTiming: .undated)
            }
        }.modalSize()
    }
}
