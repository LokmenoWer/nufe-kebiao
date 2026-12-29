import SwiftUI
import ImageIO
import UniformTypeIdentifiers

struct WeekSharing: View {
    let agenda: Agenda
    @Environment(AppModel.self) private var model
    @State var date: Date
    @State private var includeExams = false
    private var exams: [Exam] {
        (model.notebook?.exams ?? []).pending(at: .now).filter { Campus.monday($0.start) == Campus.monday(date) }
    }
    @State private var rooms = false
    @State private var personal = false
    @State private var preview: CGImage?
    @State private var exporting = false
    @State private var exported = ExportFile(data: Data())
    @State private var error = ""

    private var hasCustom: Bool { agenda.week(of: date).contains { $0.course.custom } }
    private var localOnly: Bool { agenda.week(of: date).allSatisfy { $0.course.custom } }
    private var card: SharedWeek {
        SharedWeek(
            agenda, date: date, showRooms: rooms, includeCustom: localOnly || personal, exams: includeExams ? exams : [])
    }

    var body: some View {
        let value = card
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 12) {
                    Picker(
                        "分享周次",
                        selection: Binding(
                            get: { agenda.term.week(date) },
                            set: {
                                includeExams = false; personal = false;
                                date = agenda.term.closestDay(to: agenda.term.monday($0))
                            })
                    ) {
                        ForEach(1...agenda.term.weeks, id: \.self) { week in
                            let start = agenda.term.monday(week)
                            if agenda.term.range?.overlaps(start...Campus.adding(6, to: start)) != false {
                                Text("第 \(week) 周 · " + Campus.short(start)).tag(week)
                            }
                        }
                    }.pickerStyle(.menu)
                    Divider()
                    Toggle("显示教室", isOn: $rooms).accessibilityIdentifier("share.rooms")
                    if !exams.isEmpty {
                        Divider()
                        Toggle("包含未结束的考试", isOn: $includeExams)
                    }
                    if hasCustom && !localOnly {
                        Divider()
                        Toggle("包含自建课程", isOn: $personal)
                    }
                }
                .toggleStyle(.switch).panel(18, padding: 16)
                Text("仅分享预览中的安排。图片不含姓名、学号、教师、座位号、个人备注和待办。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let preview {
                    let image = Image(decorative: preview, scale: 2)
                    image.resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(value.title)，共 \(value.count) 项安排\(rooms ? "，含教室" : "")")
                        .accessibilityIdentifier("share.preview")
                }
                if !error.isEmpty { NoteBox(message: error, color: .orange) }
            }
            .padding(18).frame(maxWidth: 650).frame(maxWidth: .infinity)
        }
        .background(Color.canvas)
        .safeAreaInset(edge: .bottom) {
            if let preview {
                let image = Image(decorative: preview, scale: 2)
                HStack(spacing: 12) {
                    Button {
                        save(preview)
                    } label: {
                        Label("存为 PNG", systemImage: "arrow.down.doc").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered).accessibilityIdentifier("share.save")
                    ShareLink(item: image, preview: SharePreview(value.title, image: image)) {
                        Label("分享图片", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("share.send")
                }
                .controlSize(.large).padding().background(.bar)
            }
        }
        .navigationTitle("分享周课表").compactTitle()
        .toolbar { CloseSheet() }
        .onChange(of: value, initial: true) { _, value in render(value) }
        .fileExporter(isPresented: $exporting, document: exported, contentType: .png, defaultFilename: value.filename) {
            if case .failure(let issue) = $0 { error = issue.localizedDescription }
        }
    }

    private func render(_ value: SharedWeek) {
        preview = nil
        error = ""
        guard value.count <= 90 else {
            error = "本周安排过多，无法生成一张清晰的图片。可使用「我的」中的日历导出。"
            return
        }
        let renderer = ImageRenderer(
            content: WeekPoster(card: value)
                .environment(\.colorScheme, .light)
                .environment(\.dynamicTypeSize, .medium)
                .environment(\.locale, Locale(identifier: "zh_CN")))
        renderer.scale = 2
        renderer.isOpaque = true
        preview = renderer.cgImage
        if preview == nil { error = "图片生成失败，请稍后重试。" }
    }

    private func save(_ image: CGImage) {
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            error = "无法创建 PNG 文件。"
            return
        }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else {
            error = "图片编码失败。"
            return
        }
        exported = ExportFile(data: data as Data)
        exporting = true
    }
}

/// 独立的固定宽度版式使导出不受窗口尺寸、设备深色模式或列表懒加载的影响。
private struct WeekPoster: View {
    let card: SharedWeek
    let ink = Color(rgb: 0x132B50)
    let secondary = Color(rgb: 0x50637B)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(card.title).font(.system(size: 42, weight: .bold))
                    Text(Campus.ymd(card.monday) + "  —  " + Campus.ymd(Campus.adding(6, to: card.monday)))
                        .font(.system(size: 20, weight: .medium, design: .rounded))
                        .foregroundStyle(secondary)
                }
                Spacer()
                Text("\(card.count)" + (card.includesExams ? " 项安排" : " 次课"))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white).padding(.vertical, 12).padding(.horizontal, 20)
                    .background(Color.inkBlue, in: Capsule())
            }
            .padding(.vertical, 18).padding(.horizontal, 6)
            ForEach(card.days) { day in
                HStack(spacing: 15) {
                    VStack(spacing: 5) {
                        Text(Campus.weekdayText(day.id)).font(.system(size: 23, weight: .bold))
                        Text(Campus.numeric(day.id)).font(.system(size: 16, weight: .medium, design: .rounded))
                            .foregroundStyle(secondary)
                    }
                    .frame(width: 68)
                    if day.lessons.isEmpty {
                        Text("无课").font(.system(size: 18, weight: .medium))
                            .foregroundStyle(secondary).padding(.leading, 12)
                            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(stride(from: 0, to: day.lessons.count, by: 3)), id: \.self) { start in
                                HStack(spacing: 8) {
                                    ForEach(start..<min(day.lessons.count, start + 3), id: \.self) { index in
                                        lesson(day.lessons[index])
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                }
                .padding(12).frame(maxWidth: .infinity)
                .background(.white, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            }
            HStack {
                Text("南财课表").fontWeight(.semibold)
                Spacer()
                Text("时间按北京时间显示")
            }
            .font(.system(size: 17)).foregroundStyle(secondary).padding(.horizontal, 6).padding(.top, 10)
        }
        .foregroundStyle(ink).padding(28).frame(width: 840)
        .background(
            LinearGradient(
                colors: [Color(rgb: 0xDCEAFD), Color(rgb: 0xF0F5FB), Color(rgb: 0xE7F1F8)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    private func lesson(_ value: SharedWeek.Lesson) -> some View {
        let color = Color(rgb: value.color)
        return VStack(alignment: .leading, spacing: 5) {
            Text(value.time).font(.system(size: 17, weight: .medium, design: .rounded)).foregroundStyle(secondary)
            Text(value.name).font(.system(size: 21, weight: .semibold))
                .lineLimit(3).minimumScaleFactor(0.78)
            if !value.room.isEmpty {
                Text(value.room).font(.system(size: 17, weight: .medium)).foregroundStyle(secondary)
                    .lineLimit(2).minimumScaleFactor(0.8)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(width: 218, alignment: .leading)
        .background(color.opacity(0.11))
        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 5) }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
