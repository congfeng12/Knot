import DesignSystem
import SwiftUI

/// Capsule that tells the person whether the matching AI assistance toggle is
/// on. Disabled uses the neutral grey palette; enabled uses a violet/blue
/// accent so the two states are visible at a glance.
struct AIStatusBadge: View {
    let isEnabled: Bool
    var compact = false

    private static let accentStart = Color(red: 0.45, green: 0.31, blue: 0.95)
    private static let accentEnd = Color(red: 0.22, green: 0.55, blue: 0.98)

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "sparkles")
                .font(.system(size: compact ? 8.5 : 9.5, weight: .semibold))
                .foregroundStyle(iconForeground)
            Text(L10n.t(isEnabled ? "智能协助 · 已开启" : "智能协助 · 未开启"))
                .font(.system(size: compact ? 9 : 9.5, weight: .medium))
                .foregroundStyle(textForeground)
                .lineLimit(1)
        }
        .padding(.horizontal, compact ? 6 : 7)
        .frame(height: compact ? 18 : 20)
        .background(background, in: Capsule())
        .overlay(
            Capsule().strokeBorder(border, lineWidth: 0.6)
        )
        .help(L10n.t(isEnabled
            ? "该弹窗的智能协助已在设置中开启"
            : "该弹窗的智能协助未开启，可在设置 → AI 中开启"))
        .accessibilityLabel(Text(L10n.t(isEnabled ? "智能协助已开启" : "智能协助未开启")))
    }

    private var iconForeground: AnyShapeStyle {
        if isEnabled {
            return AnyShapeStyle(LinearGradient(
                colors: [Self.accentStart, Self.accentEnd],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ))
        }
        return AnyShapeStyle(Color(nsColor: .tertiaryLabelColor))
    }

    private var textForeground: Color {
        if isEnabled {
            return Self.accentStart
        }
        return KnotTheme.Colors.nimbleTextTertiary
    }

    private var background: AnyShapeStyle {
        if isEnabled {
            return AnyShapeStyle(LinearGradient(
                colors: [Self.accentStart.opacity(0.13), Self.accentEnd.opacity(0.11)],
                startPoint: .leading,
                endPoint: .trailing
            ))
        }
        return AnyShapeStyle(KnotTheme.Colors.nimbleControlFill)
    }

    private var border: Color {
        isEnabled ? Self.accentStart.opacity(0.32) : KnotTheme.Colors.nimbleCardBorder
    }
}

/// Reusable AI action + result card used inside merge, branch-detail and
/// commit-detail dialogs. When the matching toggle is off this renders nothing
/// (the header still shows the grey `AIStatusBadge`).
struct AIAssistSection: View {
    let isEnabled: Bool
    @ObservedObject var controller: AIAssistController
    let isReady: Bool
    let actionTitle: String
    let idleHint: String
    let onRun: () -> Void

    private static let accent = Color(red: 0.45, green: 0.31, blue: 0.95)

    var body: some View {
        if isEnabled {
            panel
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Self.accent)
                Text(L10n.t("智能协助"))
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer(minLength: 8)
                if case .success(let text) = controller.phase {
                    CopyIconButton(text: text, help: "复制 AI 结果", fontSize: 10)
                }
                if controller.phase != .loading {
                    Button(actionTitleForCurrentPhase) {
                        onRun()
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                    .disabled(!isReady)
                }
            }

            switch controller.phase {
            case .idle:
                Text(L10n.t(idleHint))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .loading:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.t("AI 正在分析…"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            case .success(let text):
                ScrollView(.vertical, showsIndicators: true) {
                    Text(verbatim: text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
            case .failure(let message):
                Text(verbatim: message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Self.accent.opacity(0.055), Color(red: 0.22, green: 0.55, blue: 0.98).opacity(0.04)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Self.accent.opacity(0.20), lineWidth: 0.6)
        )
    }

    private var actionTitleForCurrentPhase: String {
        switch controller.phase {
        case .success: return L10n.t("重新分析")
        case .failure: return L10n.t("重试")
        case .idle, .loading: return actionTitle
        }
    }
}
