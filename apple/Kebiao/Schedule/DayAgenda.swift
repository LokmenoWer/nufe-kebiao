import SwiftUI

struct CampusCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let next: Meeting?
    let day: Date
    let now: Date
    let agenda: Agenda
    let action: () -> Void

    var body: some View {
        let active = next?.isCurrent(now) == true
        let later = (next?.day ?? day) > day
        let today = day == Campus.day(now)
        let heading = next?.hasTime == false ? "上课时间待定" : active ? "正在上课" : (later ? "下次上课" : today ? "下一节课" : "第一节课")
        let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)
        Button(action: action) {
            HStack(spacing: 0) {
                if !typeSize.isAccessibilitySize { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        if active {
                            Circle().fill(Color.mint).frame(width: 7, height: 7)
                        } else {
                            Image(systemName: next == nil ? "leaf.fill" : "clock.fill")
                        }
                        Text(next == nil ? Campus.weekdayText(day) : heading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption2.bold())
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.87))
                    if let next {
                        Text(next.course.name)
                            .font(.system(.title2, design: .rounded, weight: .bold))
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2).minimumScaleFactor(0.76)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(
                                [later ? Campus.relative(next.day, now: now) : "", next.course.clock.or(next.course.units)]
                                    .joinedNonempty(" ")
                            )
                            .monospacedDigit()
                            Text(next.course.room.or("地点待定"))
                        }
                        .font(.callout.weight(.medium)).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        .minimumScaleFactor(0.78)
                        if today && !later, let start = next.start, let end = next.end, end > now {
                            let remaining = Campus.remaining(to: active ? end : start, now: now)
                            if active {
                                ProgressView(
                                    value: min(
                                        1, max(0, now.timeIntervalSince(start) / max(1, end.timeIntervalSince(start))))
                                )
                                .progressViewStyle(.linear).tint(.mint).accessibilityLabel("上课进度")
                            }
                            Text(active ? "还有 \(remaining) 下课" : "\(remaining) 后上课")
                                .font(.caption.weight(.medium)).foregroundStyle(
                                    active ? Color.mint : Color.white.opacity(0.88))
                        }
                    } else {
                        Text(agenda.on(day).isEmpty ? "当天没有课" : "课程已结束")
                            .font(.title2.bold()).lineLimit(2)
                        Text("轻点查看其他日期").font(.subheadline).opacity(0.9)
                    }
                }
                .foregroundStyle(.white)
                .padding(.vertical, 17).padding(.trailing, 20)
                .frame(minWidth: 152, maxWidth: .infinity, minHeight: 142, alignment: .leading)
            }
            .padding(.leading, 16)
            .frame(maxWidth: .infinity)
            .background {
                ZStack {
                    CampusArt(focus: 0.23, vertical: 0.53)
                    if typeSize.isAccessibilitySize { Color(rgb: 0x081E43).opacity(0.75) }
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.10),
                            .init(color: Color(rgb: 0x082752).opacity(0.16), location: 0.26),
                            .init(color: Color(rgb: 0x0E325E).opacity(0.82), location: 0.53),
                            .init(color: Color(rgb: 0x102A55).opacity(0.94), location: 1),
                        ],
                        startPoint: .leading, endPoint: .trailing)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .clipShape(shape)
        }
        .buttonStyle(ScheduleTapStyle(shape: shape))
        .accessibilityIdentifier("agenda.focus")
    }
}

struct DayAgenda: View {
    @Environment(AppModel.self) var model
    let meetings: [Meeting]
    let day: Date
    let now: Date
    let agenda: Agenda
    let showTeachers: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(day == Campus.day(now) ? "今日课程" : "\(Campus.weekdayText(day))课程").font(.title3.bold())
                Text("\(meetings.count)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if agenda.term.range == nil {
                    Button {
                        model.modal = .course(nil)
                    } label: {
                        Label("加课", systemImage: "plus").font(.subheadline.weight(.medium))
                            .frame(minWidth: 64, minHeight: 38, alignment: .trailing).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(Color.brand)
                }
            }
            if meetings.isEmpty {
                if let range = agenda.term.range, !range.contains(day) {
                    NoteBox(message: "订阅未覆盖这一天，请刷新课表。").panel()
                } else {
                    HStack {
                        Image(systemName: "cup.and.saucer.fill").foregroundStyle(.secondary).font(.title2)
                        Text("当天没有排课").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                    }.panel()
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(meetings) { item in
                        let first = item.id == meetings.first?.id
                        let last = item.id == meetings.last?.id
                        if !first { Divider().padding(.leading, 86) }
                        Button {
                            model.modal = .meeting(item)
                        } label: {
                            CourseRow(
                                meeting: item, now: now, conflicts: !agenda.conflicts(with: item).isEmpty,
                                showTeacher: showTeachers, note: model.notebook?.current.notes[item.course.identity] != nil)
                        }
                        .buttonStyle(ScheduleTapStyle(top: first ? 20 : 0, bottom: last ? 20 : 0))
                        .accessibilityIdentifier("agenda.course")
                    }
                }
                .background(Color.panel, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
    }
}

struct CourseRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    let meeting: Meeting
    let now: Date
    let conflicts: Bool
    let showTeacher: Bool
    let note: Bool
    private var past: Bool { meeting.phase(at: now) == .finished }
    private var gray: CompletedPalette { CompletedPalette(scheme) }
    private var color: Color { past ? gray.accent : Color(rgb: meeting.color) }

    var body: some View {
        if typeSize.isAccessibilitySize {
            let c = meeting.course
            VStack(alignment: .leading, spacing: 7) {
                Text(c.name).font(.headline)
                Text(c.clock.or(c.units)).font(.body.monospacedDigit())
                let location = [c.room, showTeacher ? c.teachers : ""].joinedNonempty()
                if !location.isEmpty {
                    Text(location).font(.subheadline).foregroundStyle(past ? gray.text : Color.secondary)
                }
                if conflicts && !past { Label("时段冲突", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                if past { Label("已下课", systemImage: "checkmark.circle") }
                if meeting.isCurrent(now) { Text("上课中").foregroundStyle(Color.brand) }
                if note { Label("有备注", systemImage: "note.text").font(.footnote) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 16)
            .foregroundStyle(past ? gray.text : Color.primary)
            .overlay(alignment: .leading) { Capsule().fill(color).frame(width: 5) }
            .interactiveArea().padding(16)
            .accessibilityElement(children: .combine)
        } else {
            row
        }
    }

    private var row: some View {
        let c = meeting.course
        let active = meeting.isCurrent(now)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(c.startMinute.map(Campus.clock) ?? "第\(c.startUnit)节")
                    .font(.system(.body, design: .rounded, weight: .semibold))
                Text(c.endMinute.map(Campus.clock) ?? "第\(c.endUnit)节")
                    .font(.system(.callout, design: .rounded)).foregroundStyle(past ? gray.text : Color.secondary)
            }
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            .frame(minWidth: 50, alignment: .leading)
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 42)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(c.name).font(.headline).lineLimit(2)
                    if note {
                        Image(systemName: "note.text").font(.caption).foregroundStyle(past ? gray.text : Color.secondary)
                    }
                }
                HStack(spacing: 4) {
                    if !c.room.isEmpty { Image(systemName: "mappin").imageScale(.small) }
                    Text([c.room, showTeacher ? c.teachers : ""].joinedNonempty().or(c.units))
                }
                .font(.subheadline).foregroundStyle(past ? gray.text : Color.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            if past {
                Label("已下课", systemImage: "checkmark.circle")
                    .font(.caption2.weight(.medium)).foregroundStyle(gray.text).fixedSize()
            } else if conflicts || active {
                Text(conflicts ? "冲突" : "上课中").font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .foregroundStyle(conflicts ? Color.orange : Color.green)
                    .background((conflicts ? Color.orange : Color.green).opacity(0.12), in: Capsule())
                    .fixedSize()
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.medium)).foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(past ? gray.text : Color.primary)
        .padding(.horizontal, 15).padding(.vertical, 15)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct DayTasks: View {
    @Environment(AppModel.self) var model
    let book: Notebook
    let day: Date

    var body: some View {
        let tasks = book.assignments.filter { $0.day == day }.sorted(by: Assignment.ordered)
        VStack(spacing: 12) {
            HStack {
                Button {
                    model.modal = .tasks
                } label: {
                    HStack(spacing: 6) {
                        Text("待办").font(.title3.bold())
                        if !tasks.isEmpty {
                            Text("\(tasks.filter(\.done).count)/\(tasks.count)")
                                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }
                }.buttonStyle(.plain)
                Spacer()
                Button {
                    model.modal = .assignment(nil)
                } label: {
                    Label("添加", systemImage: "plus").font(.subheadline.weight(.medium))
                        .frame(minWidth: 64, minHeight: 38, alignment: .trailing).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(Color.brand)
            }
            if tasks.isEmpty {
                Button {
                    model.modal = .assignment(nil)
                } label: {
                    NoteBox(message: "记下作业或复习计划", symbol: "circle.dashed").panel(18, padding: 15)
                }.buttonStyle(.plain)
            } else {
                VStack(spacing: 14) {
                    ForEach(tasks) { task in
                        TaskRow(task: task) { model.modal = .assignment(task) }
                    }
                }.panel(18, padding: 15)
            }
        }
    }
}

struct TaskRow: View {
    @Environment(AppModel.self) var model
    let task: Assignment
    var detail = false
    var showDay = false
    var now = Date.now
    var open: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button {
                model.change { book in
                    if let index = book.assignments.firstIndex(where: { $0.id == task.id }) {
                        book.assignments[index].done = !task.done
                    }
                }
            } label: {
                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(task.done ? Color.green : Color.secondary)
                    .font(.title2)
                    .frame(width: 38, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(task.done ? "标为未完成" : "标为完成")
            .accessibilityValue(task.title)
            Button(action: open) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        if task.priority != .none {
                            Text(task.priority.symbol).font(.subheadline.bold()).foregroundStyle(.orange)
                                .accessibilityLabel(task.priority.label + "优先级")
                        }
                        Text(task.title).strikethrough(task.done).lineLimit(2).foregroundStyle(
                            task.done ? .secondary : .primary)
                        Spacer(minLength: 2)
                        if task.alarm != nil { Image(systemName: "bell.fill").font(.caption2).foregroundStyle(.secondary) }
                        if task.timing != .undated && !showDay {
                            Text(task.timeText).monospacedDigit().font(.callout)
                                .foregroundStyle(task.isOverdue(at: now) ? Color.orange : Color.secondary).fixedSize()
                        }
                    }
                    if let course = task.course, !showDay {
                        Label(course.name, systemImage: "book.closed").font(.caption).foregroundStyle(.secondary)
                    }
                    if detail && !task.note.isEmpty {
                        Text(task.note).font(.footnote).lineLimit(2).foregroundStyle(.secondary)
                    }
                    if showDay {
                        Text(task.dueText(at: now)).font(.footnote)
                            .foregroundStyle(task.isOverdue(at: now) ? Color.orange : Color.secondary)
                    }
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
}
