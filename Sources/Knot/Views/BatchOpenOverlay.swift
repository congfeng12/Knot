import DesignSystem
import SwiftUI

/// Modal progress card shown while a selected parent folder's child
/// repositories are being opened into project tabs. The surrounding view
/// animates this card in/out with a spring transition; each completed project
/// advances the linear progress bar and counter with an ease-out update.
struct BatchOpenOverlay: View {
    let progress: AppModel.BatchOpenProgress

    private var percent: Int {
        Int((progress.fraction * 100).rounded())
    }

    private var statusText: String {
        if progress.completed >= progress.total {
            return L10n.tFormat("已完成 %d / %d", progress.completed, progress.total)
        }
        let current = min(progress.completed + 1, progress.total)
        if let name = progress.currentName, !name.isEmpty {
            return L10n.tFormat("正在加载 %d / %d：%@", current, progress.total, name)
        }
        return L10n.tFormat("正在加载 %d / %d", current, progress.total)
    }

    var body: some View {
        ZStack {
            KnotTheme.Colors.nimbleScrim
                .ignoresSafeArea()
                .contentShape(Rectangle())

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(KnotTheme.Colors.nimbleModified.opacity(0.12))
                            .frame(width: 32, height: 32)
                        Image(systemName: "folder.badge.gearshape")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: L10n.t("正在加载项目"))
                            .font(KnotTheme.Fonts.title)
                            .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        Text(verbatim: progress.sourceName)
                            .font(KnotTheme.Fonts.small)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 8)

                    Text(verbatim: "\(percent)%")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }

                DetailLoadingProgressBar(progress: progress.fraction)

                HStack(spacing: 6) {
                    Text(verbatim: statusText)
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentTransition(.opacity)

                    Spacer(minLength: 0)

                    if progress.failures > 0 {
                        Text(verbatim: L10n.tFormat("%d 个失败", progress.failures))
                            .font(KnotTheme.Fonts.smallMedium)
                            .foregroundStyle(KnotTheme.Colors.actionDestructive)
                    }
                }

                if progress.failures > 0 {
                    Text(verbatim: L10n.tFormat("%d 个项目加载失败，完成后可在主窗口重试。", progress.failures))
                        .font(KnotTheme.Fonts.footnote)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(18)
            .frame(width: 390)
            .background(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.overlay, style: .continuous)
                    .fill(KnotTheme.Colors.nimbleBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.overlay, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.7)
            )
            .shadow(color: KnotTheme.Elevation.overlayShadow, radius: KnotTheme.Elevation.overlayRadius, y: KnotTheme.Elevation.overlayY)
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(Text(verbatim: L10n.t("正在加载项目")))
        .accessibilityValue(Text(verbatim: statusText))
    }
}
