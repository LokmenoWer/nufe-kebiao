import SwiftUI

#if os(iOS)
import UIKit
#endif

/// 课表上的课程和日期只响应自身范围内的轻点，辅助功能仍可直接激活按钮。
struct ScheduleTapStyle<S: Shape>: PrimitiveButtonStyle {
    let shape: S

    func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        configuration.label
            .contentShape(shape)
            .overlay {
                ScheduleTapArea(shape: shape, action: configuration.trigger)
                    .clipShape(shape)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { configuration.trigger() }
        #else
        Button(configuration).buttonStyle(.plain)
        #endif
    }
}

extension ScheduleTapStyle where S == UnevenRoundedRectangle {
    init(top: CGFloat = 0, bottom: CGFloat) {
        shape = UnevenRoundedRectangle(
            topLeadingRadius: top, bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous)
    }
}

#if os(iOS)
/// 直接跟踪触摸，不在每个单元格里注册会抢占滚动和切周的拖动手势。
private struct ScheduleTapArea<S: Shape>: UIViewRepresentable {
    let shape: S
    let action: () -> Void

    func makeUIView(context: Context) -> TapView { TapView() }

    func updateUIView(_ view: TapView, context: Context) {
        view.target = self
        view.isUserInteractionEnabled = context.environment.isEnabled
    }

    final class TapView: UIView {
        var target: ScheduleTapArea?
        private var start: (point: CGPoint, time: TimeInterval)? {
            didSet { backgroundColor = start == nil ? .clear : UIColor.label.withAlphaComponent(0.07) }
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            bounds.contains(point) && target?.shape.path(in: bounds).contains(point) == true
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = touches.first, point(inside: touch.location(in: self), with: event) else { return }
            start = (touch.location(in: nil), touch.timestamp)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            if !isTap(touches.first) { start = nil }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            start = nil
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            defer { start = nil }
            guard let touch = touches.first, isTap(touch), point(inside: touch.location(in: self), with: event) else {
                return
            }
            target?.action()
        }

        private func isTap(_ touch: UITouch?) -> Bool {
            guard let touch, let start, touch.timestamp - start.time < 0.5 else { return false }
            // 使用窗口坐标，避免随内容一起移动。任意一次移动超限后，即使滑回起点也不再打开。
            let point = touch.location(in: nil)
            return hypot(point.x - start.point.x, point.y - start.point.y) < 12
        }
    }
}
#endif
