import AppKit
import SwiftUI

/// 全局动效参数。所有 hover、按压、面板、浮层和进度动画从这里取值，
/// 并在 Reduce Motion 开启时自动降级。
public enum KnotMotion {
    public static let hover = Animation.easeOut(duration: 0.12)
    public static let press = Animation.easeOut(duration: 0.10)
    public static let quick = Animation.easeInOut(duration: 0.16)
    public static let panel = Animation.easeInOut(duration: 0.22)
    public static let overlay = Animation.easeInOut(duration: 0.26)
    public static let modalSpring = Animation.spring(response: 0.34, dampingFraction: 0.86)
    public static let progress = Animation.easeOut(duration: 0.24)
    public static let indeterminate = Animation.linear(duration: 1.05).repeatForever(autoreverses: false)
    public static let indeterminatePulse = Animation.easeInOut(duration: 1.05).repeatForever(autoreverses: true)

    public static var systemReduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// 在 MainActor/AppModel 等非 View 环境执行动画；开启 Reduce Motion 时直接执行。
    @MainActor
    public static func perform<Result>(_ animation: Animation, _ body: () -> Result) -> Result {
        if systemReduceMotion { return body() }
        return withAnimation(animation) { body() }
    }

    /// 视图状态切换用的别名，便于在事件回调中显式驱动动画。
    @MainActor
    @discardableResult
    public static func withMotion<Result>(_ animation: Animation, _ body: () -> Result) -> Result {
        perform(animation, body)
    }
}

public extension View {
    func knotAnimation<Value: Equatable>(_ animation: Animation, value: Value) -> some View {
        modifier(KnotMotionModifier(animation: animation, value: value))
    }

    func knotHoverAnimation(_ isHovered: Bool) -> some View {
        knotAnimation(KnotMotion.hover, value: isHovered)
    }

    func knotPressAnimation(_ isPressed: Bool) -> some View {
        knotAnimation(KnotMotion.press, value: isPressed)
    }
}

private struct KnotMotionModifier<Value: Equatable>: ViewModifier {
    let animation: Animation
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}
