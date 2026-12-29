import SwiftUI

struct WidgetExamBoard: View {
    @Environment(\.colorScheme) private var scheme
    let plan: WidgetExamPlan
    let size: WidgetAgenda.Size

    private var accent: Color { Color(rgb: scheme == .dark ? 0xff9785 : 0xb9382d) }
    private var heading: String { plan.active ? "考试中" : "下一场考试" }

    var body: some View {
        Group {
            if let exam = plan.focus {
                switch size {
                case .small: small(exam)
                case .medium: hero(exam)
                case .large: expanded(exam)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Label("考试安排", systemImage: "calendar.badge.checkmark").font(.headline).foregroundStyle(accent)
                    Text(plan.notice ?? plan.label).font(.subheadline.weight(.medium))
                    Text("点按查看或添加考试").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.78)
    }

    private func small(_ exam: WidgetItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(plan.active ? "考试中" : "下一场").foregroundStyle(accent)
                Spacer(minLength: 0)
                if plan.notice != nil {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .accessibilityLabel(plan.notice ?? "")
                }
                Text(Campus.numeric(exam.start) + " " + Campus.weekdayText(exam.start)).foregroundStyle(.secondary)
            }.font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 0)
            Text(exam.name).font(.system(size: 18, weight: .bold)).lineLimit(2)
            Text(exam.examTime).font(.system(size: 15, weight: .semibold, design: .rounded))
            Text(exam.examRoom(short: true)).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            countdown
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var countdown: some View {
        HStack(spacing: 4) {
            if plan.interval == nil { Image(systemName: "hourglass") }
            Text(plan.label)
            if let timer = plan.interval {
                Text(timerInterval: timer, countsDown: true).monospacedDigit()
                    .frame(
                        width: (timer.upperBound.timeIntervalSince(plan.now) < 3600 ? 43 : 65) * (size == .small ? 0.9 : 1),
                        alignment: .leading)
            }
        }
        .font(.system(size: size == .small ? 13 : 15, weight: .bold, design: .rounded))
        .foregroundStyle(accent)
    }

    private func hero(_ exam: WidgetItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Label(heading, systemImage: "pencil.and.list.clipboard")
                    .font(.system(size: 15, weight: .semibold))
                if plan.exams.count > 1 {
                    Text("共 \(plan.exams.count) 场")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                countdown
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(accent.opacity(0.10), in: Capsule())
            }
            Spacer(minLength: 0)
            HStack(spacing: 14) {
                dateTile(exam.start)
                VStack(alignment: .leading, spacing: 4) {
                    Text(exam.name).font(.system(size: 21, weight: .bold)).lineLimit(size == .large ? 2 : 1)
                    Text(exam.examTime).font(.system(size: 16, weight: .semibold, design: .rounded))
                    HStack(spacing: 4) {
                        Image(systemName: "mappin.and.ellipse")
                        ViewThatFits(in: .horizontal) {
                            Text(exam.examRoom(short: false)).fixedSize()
                            Text(exam.examRoom(short: true))
                        }
                    }.font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
            if let notice = plan.notice {
                warning(notice)
            } else if let overlap = plan.overlap {
                warning("与\(overlap.exam ? "考试" : "课程")「\(overlap.name)」\(Campus.interval(overlap.start, overlap.end)) 重叠")
            } else if plan.active {
                ProgressView(timerInterval: exam.start...exam.end, countsDown: false)
                    .tint(accent).labelsHidden()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 12, weight: .medium)).foregroundStyle(accent)
    }

    private func dateTile(_ date: Date) -> some View {
        let month = Campus.calendar.component(.month, from: date)
        let day = Campus.calendar.component(.day, from: date)
        return VStack(spacing: 1) {
            Text("\(month) 月")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 19)
                .background(Color(rgb: 0xc34536))
            Text("\(day)").font(.system(size: 27, weight: .bold, design: .rounded))
            Text(Campus.weekdayText(date)).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .padding(.bottom, 4)
        }
        .frame(width: 62)
        .background(accent.opacity(0.075))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func expanded(_ exam: WidgetItem) -> some View {
        GeometryReader { geo in
            let header = min(145, geo.size.height * 0.435)
            let sections = plan.sections(height: geo.size.height - header - 12)
            VStack(alignment: .leading, spacing: 0) {
                hero(exam).frame(height: header)
                Divider().padding(.vertical, 5)
                if sections.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("考试信息").font(.headline)
                        Text(
                            [
                                exam.units, Campus.ymd(exam.start),
                                "时长 \(Int(exam.end.timeIntervalSince(exam.start) / 60)) 分钟",
                            ].joinedNonempty())
                        Text("当天没有其他待上课程").foregroundStyle(.secondary)
                    }.font(.subheadline).padding(.top, 10)
                } else {
                    ForEach(sections) { section in
                        HStack {
                            Text(section.title).font(.system(size: 15, weight: .semibold))
                            Spacer()
                            if section.total > section.rows.count {
                                Text("另有 \(section.total - section.rows.count) 项").font(.caption).foregroundStyle(
                                    .secondary)
                            }
                        }.frame(height: 32)
                        ForEach(section.rows) { row in
                            Link(destination: row.link) { detail(row).frame(height: 44) }
                        }
                    }
                }
            }
        }
    }

    private func detail(_ item: WidgetItem) -> some View {
        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.exam ? Campus.numeric(item.start) : (item.hasTime ? Campus.clock(item.start) : item.units))
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Text(item.exam ? Campus.weekdayText(item.start) : item.hasTime ? Campus.clock(item.end) : "时间待定")
                    .font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
            }.frame(width: 49, alignment: .leading)
            Capsule().fill(item.exam ? accent : Color(rgb: item.color)).frame(width: 3, height: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.system(size: 15, weight: .semibold))
                Text(
                    item.exam
                        ? [item.examTime, item.examRoom(short: true)].joinedNonempty()
                        : [item.units, item.roomCode].joinedNonempty()
                )
                .font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if plan.overlaps(item) {
                Text("时间重叠").font(.system(size: 11, weight: .medium)).foregroundStyle(accent)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(accent.opacity(0.1), in: Capsule())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.primary)
    }
}
