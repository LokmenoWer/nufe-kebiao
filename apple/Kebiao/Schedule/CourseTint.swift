import SwiftUI

/// 拖动系统取色器时仅在此预览，点应用后再写本机课表、小组件与日历。
struct CourseTint: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.self) private var environment
    let meeting: Meeting
    let suggested: UInt32
    let commit: (UInt32?) -> Bool
    @State private var selected: Color
    @State private var reset = false
    @State private var issue = false

    init(meeting: Meeting, color: UInt32, suggested: UInt32, commit: @escaping (UInt32?) -> Bool) {
        self.meeting = meeting
        self.suggested = suggested
        self.commit = commit
        _selected = State(initialValue: Color(rgb: color))
    }

    private var value: UInt32 {
        let resolved = selected.resolve(in: environment)
        return CourseColors.rgb(resolved.red, resolved.green, resolved.blue)
    }

    var body: some View {
        let rgb = value
        let name = CourseColors.name(rgb)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(meeting.course.name).font(.title3.bold())
                    Text([meeting.course.clock.or(meeting.course.units), meeting.course.location].joinedNonempty())
                        .font(.subheadline)
                }
                .foregroundStyle(CourseColors.darkText(on: rgb) ? Color.black : Color.white)
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(rgb: rgb), in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.14)))

                LabeledContent("当前颜色", value: reset ? "默认 · " + name : name)
                    .accessibilityIdentifier("tint.current")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44), spacing: 8), count: 5), spacing: 7) {
                    ForEach(CourseColors.palette, id: \.self) { tint in
                        Button {
                            reset = false
                            selected = Color(rgb: tint)
                        } label: {
                            Circle().fill(Color(rgb: tint)).frame(width: 33, height: 33)
                                .overlay {
                                    if rgb == tint {
                                        Image(systemName: "checkmark").bold()
                                            .foregroundStyle(CourseColors.darkText(on: tint) ? Color.black : Color.white)
                                    }
                                }
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(CourseColors.name(tint))
                        .help(CourseColors.name(tint))
                        .accessibilityAddTraits(rgb == tint ? .isSelected : [])
                    }
                }
                ColorPicker(
                    "自选颜色",
                    selection: Binding(
                        get: { selected },
                        set: {
                            reset = false
                            selected = $0
                        }), supportsOpacity: false)
                Button("恢复默认配色", systemImage: "arrow.counterclockwise") {
                    reset = true
                    selected = Color(rgb: suggested)
                }
                Text("本学期这门课的所有课次都会使用所选颜色。已下课的课次仍按显示设置处理。")
                    .font(.footnote).foregroundStyle(.secondary)
                if issue {
                    NoteBox(message: "配色未保存。请返回检查课程是否有变动，再重试。", color: .orange)
                }
            }.padding(22)
        }
        .navigationTitle("课程配色").compactTitle()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("应用") {
                    if commit(reset ? nil : rgb) { dismiss() } else { issue = true }
                }.accessibilityIdentifier("tint.apply")
            }
        }
    }
}
