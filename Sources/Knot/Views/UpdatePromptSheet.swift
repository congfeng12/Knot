import AppKit
import DesignSystem
import SwiftUI

/// Update prompt shown when a newer GitHub release is discovered. It doubles
/// as the download/extract/install progress surface before the app relaunches.
struct UpdatePromptSheet: View {
    @EnvironmentObject private var appModel: AppModel
    let update: AppUpdateInfo

    private var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    private var notes: String {
        update.notes.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if !notes.isEmpty {
                notesSection
            }

            updateStateSection

            actionRow
        }
        .padding(20)
        .frame(width: 460)
        .background(KnotTheme.Colors.nimbleBackground)
        .interactiveDismissDisabled(appModel.isUpdating)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
                )

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tFormat("发现新版本 %@", update.version))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                Text(verbatim: "\(currentVersion) → \(update.version)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.t("更新说明"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            ScrollView(.vertical, showsIndicators: true) {
                Text(verbatim: notes)
                    .font(.system(size: 11.5))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 190)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.75),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.7)
        )
    }

    @ViewBuilder
    private var updateStateSection: some View {
        switch appModel.updateInstallState {
        case .idle:
            Text(L10n.t("是否立即下载并安装更新？安装完成后 Knot 会自动重启。"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .downloading(let progress, let received, let total):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(L10n.t("正在下载更新…"))
                        .font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 8)
                    if total > 0 {
                        Text(verbatim: "\(Int((progress * 100).rounded()))%")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                DetailLoadingProgressBar(progress: total > 0 ? progress : nil)
                if let bytes = UpdateDownloadProgress(
                    fraction: progress,
                    receivedBytes: received,
                    totalBytes: total
                ).formattedByteProgress {
                    Text(verbatim: bytes)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                KnotTheme.Colors.nimbleCardBackground.opacity(0.75),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.7)
            )
        case .extracting:
            DetailLoadingCard(title: L10n.t("正在解压更新包…"))
        case .installing:
            DetailLoadingCard(title: L10n.t("正在安装更新…"))
        case .restarting:
            DetailLoadingCard(
                title: L10n.t("更新完成，正在重启…"),
                detail: L10n.t("Knot 将自动重新启动以完成更新。")
            )
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("更新失败"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                Text(verbatim: message)
                    .font(.system(size: 11))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                KnotTheme.Colors.nimbleNegative.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleNegative.opacity(0.22), lineWidth: 0.7)
            )
        }
    }

    @ViewBuilder
    private var actionRow: some View {
        HStack(spacing: 10) {
            switch appModel.updateInstallState {
            case .downloading:
                Button(L10n.t("取消下载")) {
                    appModel.cancelUpdateInstall()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                Spacer(minLength: 0)
            case .extracting, .installing, .restarting:
                Spacer(minLength: 0)
            case .failed:
                Button(L10n.t("打开下载页面")) {
                    NSWorkspace.shared.open(update.htmlURL)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                Button(L10n.t("稍后")) {
                    appModel.dismissUpdatePrompt()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                Spacer(minLength: 0)
                Button(L10n.t("重试")) {
                    appModel.startUpdateInstall()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
            case .idle:
                Button(L10n.t("稍后")) {
                    appModel.dismissUpdatePrompt()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                Spacer(minLength: 0)
                if update.preferredDownloadURL != nil {
                    Button(L10n.t("立即更新")) {
                        appModel.startUpdateInstall()
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.primary))
                } else {
                    Button(L10n.t("打开下载页面")) {
                        NSWorkspace.shared.open(update.htmlURL)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.primary))
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}
