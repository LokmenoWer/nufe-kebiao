import SwiftUI

extension Color {
    init(rgb: UInt32) {
        self.init(
            .sRGB, red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
            blue: Double(rgb & 255) / 255, opacity: 1)
    }
    static let inkBlue = Color(rgb: 0x2868D9)
}

/// 用不透明的中性灰盖住课程色和今日底纹，保留可读的文字对比度。
struct CompletedPalette {
    let background: Color
    let text: Color
    let accent: Color

    init(_ scheme: ColorScheme) {
        let dark = scheme == .dark
        background = Color(white: dark ? 0.18 : 0.91)
        text = Color(white: dark ? 0.73 : 0.37)
        accent = Color(white: dark ? 0.58 : 0.50)
    }
}
