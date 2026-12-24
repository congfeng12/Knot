import DesignSystem
import SwiftUI

/// 个人访问令牌保存状态角标：使用渐变胶囊明确展示令牌已保存。
struct SavedCredentialBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "checkmark")
                .font(.system(size: 8, weight: .bold))
            Text(L10n.t("令牌已保存"))
                .font(.system(size: 9.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(
            LinearGradient(
                colors: [
                    KnotTheme.Colors.actionPrimary,
                    Color(red: 0.56, green: 0.34, blue: 0.96),
                ],
                startPoint: .leading,
                endPoint: .trailing
            ),
            in: Capsule(style: .continuous)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.5)
        )
        .shadow(
            color: Color(red: 0.56, green: 0.34, blue: 0.96).opacity(0.24),
            radius: 3,
            y: 1
        )
        .accessibilityLabel(L10n.t("个人访问令牌已保存"))
    }
}
