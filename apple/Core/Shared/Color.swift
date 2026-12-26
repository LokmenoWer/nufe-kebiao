import SwiftUI

extension Color {
    init(rgb: UInt32) {
        self.init(
            .sRGB, red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
            blue: Double(rgb & 255) / 255, opacity: 1)
    }
    static let inkBlue = Color(rgb: 0x2868D9)
}
