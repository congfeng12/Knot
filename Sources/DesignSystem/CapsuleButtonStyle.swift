import SwiftUI

/// App-wide action-button style: a filled or tinted capsule that matches the
/// light, rounded surfaces used by Knot's sheets and preferences window.
public struct KnotCapsuleButtonStyle: ButtonStyle {
    public enum Kind {
        case primary
        case secondary
        case destructive
    }

    public enum Size {
        case compact
        case regular
        case large

        var height: CGFloat {
            switch self {
            case .compact: return 24
            case .regular: return 28
            case .large: return 34
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .compact: return 12
            case .regular: return 15
            case .large: return 18
            }
        }

        var fontSize: CGFloat {
            switch self {
            case .compact: return 11
            case .regular: return 12
            case .large: return 12.5
            }
        }
    }

    private let kind: Kind
    private let size: Size
    private let fixedWidth: CGFloat?

    public init(_ kind: Kind = .secondary, size: Size = .regular, fixedWidth: CGFloat? = nil) {
        self.kind = kind
        self.size = size
        self.fixedWidth = fixedWidth
    }

    public func makeBody(configuration: Configuration) -> some View {
        CapsuleButtonBody(
            configuration: configuration,
            kind: kind,
            size: size,
            fixedWidth: fixedWidth
        )
    }

    private struct CapsuleButtonBody: View {
        let configuration: ButtonStyle.Configuration
        let kind: Kind
        let size: Size
        let fixedWidth: CGFloat?

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: size.fontSize, weight: .medium))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .padding(.horizontal, size.horizontalPadding)
                .frame(width: fixedWidth, height: size.height)
                .background(Capsule(style: .continuous).fill(fill))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(border, lineWidth: borderWidth)
                )
                .contentShape(Capsule(style: .continuous))
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .knotPressAnimation(configuration.isPressed)
                .knotHoverAnimation(isHovered)
                .onHover { isHovered = $0 }
        }

        private var foreground: Color {
            guard isEnabled else { return .secondary }
            switch kind {
            case .primary, .destructive:
                return .white
            case .secondary:
                return .primary
            }
        }

        private var fill: Color {
            guard isEnabled else {
                return KnotTheme.Colors.nimbleControlFill
            }
            switch kind {
            case .primary:
                return KnotTheme.Colors.actionPrimary.opacity(
                    configuration.isPressed ? 0.82 : (isHovered ? 0.90 : 1)
                )
            case .destructive:
                return KnotTheme.Colors.actionDestructive.opacity(
                    configuration.isPressed ? 0.82 : (isHovered ? 0.90 : 1)
                )
            case .secondary:
                if configuration.isPressed { return KnotTheme.Colors.nimblePressedFill }
                return isHovered ? KnotTheme.Colors.nimbleControlFill : KnotTheme.Colors.nimbleHoverFill
            }
        }

        private var border: Color {
            guard isEnabled else { return KnotTheme.Colors.nimbleCardBorder.opacity(0.5) }
            switch kind {
            case .primary, .destructive:
                return .clear
            case .secondary:
                return KnotTheme.Colors.nimbleCardBorder
            }
        }

        private var borderWidth: CGFloat {
            kind == .secondary && isEnabled ? 0.5 : 0
        }
    }
}

/// Circular icon button for sheet headers (close, dismiss, clear-style
/// controls). A circle is the equal-width capsule of the same visual language.
public struct KnotCircleButtonStyle: ButtonStyle {
    private let diameter: CGFloat

    public init(diameter: CGFloat = 24) {
        self.diameter = diameter
    }

    public func makeBody(configuration: Configuration) -> some View {
        CircleButtonBody(configuration: configuration, diameter: diameter)
    }

    private struct CircleButtonBody: View {
        let configuration: ButtonStyle.Configuration
        let diameter: CGFloat

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .frame(width: diameter, height: diameter)
                .background(
                    Circle().fill(
                        isEnabled
                            ? (configuration.isPressed
                                ? KnotTheme.Colors.nimblePressedFill
                                : (isHovered ? KnotTheme.Colors.nimbleControlFill : KnotTheme.Colors.nimbleHoverFill))
                            : Color.clear
                    )
                )
                .contentShape(Circle())
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .opacity(isEnabled ? 1 : 0.38)
                .knotPressAnimation(configuration.isPressed)
                .knotHoverAnimation(isHovered)
                .onHover { isHovered = $0 }
        }
    }
}
