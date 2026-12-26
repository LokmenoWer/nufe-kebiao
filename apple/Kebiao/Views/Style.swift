import SwiftUI
import ImageIO

extension Color {
    static var canvas: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }
    static var panel: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }
    static var separator: Color {
        #if os(iOS)
        Color(uiColor: .separator)
        #else
        Color(nsColor: .separatorColor)
        #endif
    }
    static var brand: Color {
        #if os(iOS)
        Color(uiColor: .systemBlue)
        #else
        Color(nsColor: .controlAccentColor)
        #endif
    }
}

extension View {
    @ViewBuilder func compactTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    @ViewBuilder func modalSize(width: CGFloat = 540, height: CGFloat = 640) -> some View {
        #if os(macOS)
        frame(
            minWidth: min(440, width), idealWidth: width, maxWidth: .infinity,
            minHeight: min(420, height), idealHeight: height, maxHeight: .infinity
        )
        .frame(width: width, height: height)
        #else
        presentationDragIndicator(.visible)
        #endif
    }

    @ViewBuilder func plainInput(numeric: Bool = false, url: Bool = false) -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never)
            .keyboardType(numeric ? .numberPad : url ? .URL : .default)
            .autocorrectionDisabled()
        #else
        autocorrectionDisabled()
        #endif
    }

    func panel(_ radius: CGFloat = 20, padding: CGFloat = 18) -> some View {
        self.padding(padding)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    func interactiveArea() -> some View {
        self.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

struct CampusArt: View {
    @Environment(\.colorScheme) private var scheme
    var focus: CGFloat = 0.32
    var vertical: CGFloat = 0.56

    private static let day = image("xianlin")
    private static let night = image("xianlin-night")
    private static func image(_ name: String) -> CGImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "webp"),
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    var body: some View {
        GeometryReader { geo in
            if let image = scheme == .dark ? Self.night : Self.day {
                let size = geo.size
                let ratio = CGFloat(image.width) / CGFloat(image.height)
                let width = max(size.width, size.height * ratio)
                let height = width / ratio
                Image(decorative: image, scale: 1)
                    .resizable().frame(width: width, height: height)
                    .offset(
                        x: min(0, max(size.width - width, size.width * focus - width * 0.317)),
                        y: (size.height - height) * vertical)
            } else {
                LinearGradient(colors: [.cyan, .inkBlue], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

struct IconTile: View {
    var symbol: String
    var color: Color
    var size: CGFloat = 36

    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.47, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct RoundTool: View {
    var title: String
    var symbol: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.medium))
                .frame(width: 36, height: 36)
                .background(.primary.opacity(0.055), in: Circle())
                .contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(title).help(title)
    }
}

struct NoteBox: View {
    let message: String
    var symbol = "info.circle"
    var color: Color = .secondary

    var body: some View {
        Label {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.callout).foregroundStyle(color)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PrimaryAction: View {
    var title: String
    var symbol: String
    var busy = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().controlSize(.small) } else { Image(systemName: symbol) }
                Text(title)
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .buttonBorderShape(.capsule)
        .disabled(busy)
    }
}

struct CloseSheet: ToolbarContent {
    @Environment(\.dismiss) private var dismiss
    var title = "完成"
    var body: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button(title) { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }
}

struct SheetTitle: ViewModifier {
    let title: String
    func body(content: Content) -> some View {
        content.navigationTitle(title).compactTitle().toolbar { CloseSheet() }
    }
}

extension Preferences {
    var scheme: ColorScheme? { appearance == "浅色" ? .light : appearance == "深色" ? .dark : nil }
}

extension AppModel {
    func setting<Value>(_ path: WritableKeyPath<Preferences, Value>, schedule: Bool = false) -> Binding<Value> {
        Binding(
            get: { self.prefs[keyPath: path] },
            set: { next in self.change({ $0.preferences[keyPath: path] = next }, schedule: schedule) }
        )
    }
}
