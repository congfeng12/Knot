import AppKit
import DesignSystem
import SwiftUI

struct CloneSheet: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var remoteURL = ""
    @State private var destination = ""
    @State private var isCloning = false
    @State private var cloneTask: Task<Void, Never>?

    private var showsProgress: Bool {
        appModel.cloneProgress != nil
    }

    var body: some View {
        formContent
            .opacity(showsProgress ? 0 : 1)
            .allowsHitTesting(!showsProgress)
            .accessibilityHidden(showsProgress)
            .overlay {
                if let progress = appModel.cloneProgress {
                    CloneProgressOverlay(
                        progress: progress,
                        onCancel: { cancelClone() },
                        onRetry: { startClone() },
                        onReport: {
                            reportCloneFailure(
                                errorText: progress.errorMessage ?? L10n.t("克隆失败"),
                                remote: progress.remote,
                                destination: progress.destination
                            )
                        },
                        onBack: { appModel.clearCloneProgress() },
                        onClose: { dismiss() }
                    )
                    .id(progress.id)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .center)))
                }
            }
            .frame(width: 520)
            .knotSheetSurface()
            .knotAnimation(KnotMotion.modalSpring, value: showsProgress)
        .interactiveDismissDisabled(showsProgress)
        .onAppear {
            appModel.cloneError = nil
            if appModel.cloneProgress != nil {
                appModel.clearCloneProgress()
            }
        }
        .onDisappear {
            cloneTask?.cancel()
            cloneTask = nil
            appModel.clearCloneProgress()
        }
    }

    // MARK: - Form

    private var formContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t("克隆仓库"))
                .font(KnotTheme.Fonts.largeTitle)
            Text(L10n.t("支持 HTTPS / SSH 地址，凭据使用系统 credential helper 或 ssh-agent。"))
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("仓库地址"))
                    .font(KnotTheme.Fonts.smallMedium)
                    .foregroundStyle(.secondary)
                TextField("https://github.com/owner/repo.git", text: $remoteURL)
                    .knotFieldSurface()
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("保存到"))
                    .font(KnotTheme.Fonts.smallMedium)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField(L10n.t("选择目录…"), text: $destination)
                        .knotFieldSurface()
                    Button(L10n.t("选择…")) { chooseDestination() }
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
            }

            if let error = appModel.cloneError, !error.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Text(verbatim: error)
                        .font(KnotTheme.Fonts.small)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Spacer(minLength: 6)
                    IssueReportButton(
                        operation: L10n.t("克隆仓库"),
                        errorText: error,
                        gitVersion: appModel.gitVersion,
                        extraInfo: [
                            "远端地址": remoteURL,
                            "目标目录": destination,
                        ]
                    )
                }
            }

            HStack {
                Spacer()
                Button(L10n.t("取消")) {
                    cancelClone()
                    if !isCloning {
                        dismiss()
                    }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                .keyboardShortcut(.cancelAction)
                .disabled(isCloning)
                Button(L10n.t("克隆")) { startClone() }
                    .buttonStyle(KnotCapsuleButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canClone)
            }
        }
        .padding(20)
    }

    private var canClone: Bool {
        !remoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isCloning
    }

    private func reportCloneFailure(
        errorText: String,
        remote: String,
        destination: URL
    ) {
        IssueReportCenter.shared.report(
            errorText: errorText,
            context: IssueReportContext(
                operation: L10n.t("克隆仓库"),
                gitVersion: appModel.gitVersion,
                extraInfo: [
                    "远端地址": remote,
                    "目标目录": destination.path,
                ]
            )
        )
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L10n.t("Choose")
        panel.message = L10n.t("Choose the parent folder for the clone")
        if panel.runModal() == .OK, let url = panel.url {
            destination = url.path
        }
    }

    private func startClone() {
        guard canClone else { return }
        let url = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = URL(fileURLWithPath: destination, isDirectory: true)
        let name = repositoryName(from: url)
        let target = parent.appendingPathComponent(name, isDirectory: true)
        appModel.cloneError = nil
        isCloning = true
        cloneTask?.cancel()
        cloneTask = Task { @MainActor in
            let succeeded = await appModel.clone(remote: url, destination: target)
            if succeeded {
                let duration = AppModel.cloneSuccessDisplayDuration
                try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                guard !Task.isCancelled else { return }
                dismiss()
                return
            }
            isCloning = false
            if appModel.cloneError == nil {
                // Cancellation returns to the editable form without an error.
                appModel.clearCloneProgress()
            }
        }
    }

    private func cancelClone() {
        guard isCloning else {
            appModel.clearCloneProgress()
            return
        }
        cloneTask?.cancel()
    }

    private func repositoryName(from url: String) -> String {
        var name = url
        if name.hasSuffix(".git") { name.removeLast(4) }
        if name.hasSuffix("/") { name.removeLast() }
        return URL(fileURLWithPath: name).lastPathComponent.isEmpty
            ? "repository"
            : (name as NSString).lastPathComponent
    }
}

/// Animated progress dialog layered over the clone form. It moves through
/// running -> success/failure with a spring card transition, rotating glyph,
/// determinate/indeterminate progress bar and numeric percentage updates.
private struct CloneProgressOverlay: View {
    let progress: AppModel.CloneProgress
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onReport: () -> Void
    let onBack: () -> Void
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotation: Double = 0

    private var percent: Int {
        Int((progress.fraction * 100).rounded())
    }

    private var accent: Color {
        switch progress.phase {
        case .running: return KnotTheme.Colors.nimbleModified
        case .success: return KnotTheme.Colors.nimblePositive
        case .failure: return KnotTheme.Colors.nimbleNegative
        }
    }

    private var title: String {
        switch progress.phase {
        case .running: return L10n.t("正在克隆项目")
        case .success: return L10n.t("克隆完成")
        case .failure: return L10n.t("克隆失败")
        }
    }

    private var stageTitle: String {
        switch progress.metrics.stage {
        case .preparing: return L10n.t("准备克隆…")
        case .enumerating: return L10n.t("枚举对象…")
        case .counting: return L10n.t("统计对象…")
        case .compressing: return L10n.t("压缩对象…")
        case .receiving: return L10n.t("接收对象…")
        case .resolving: return L10n.t("处理增量…")
        case .updating: return L10n.t("更新工作区…")
        case .completed: return L10n.t("克隆完成")
        }
    }

    var body: some View {
        card
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(KnotTheme.Colors.nimbleScrim.opacity(0.85))
            .contentShape(Rectangle())
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(Text(verbatim: progress.displayName))
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            switch progress.phase {
            case .running:
                runningContent
            case .success:
                successContent
            case .failure:
                failureContent
            }
        }
        .padding(16)
        .frame(width: 390, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleBackground,
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.overlay, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.overlay, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.7)
        )
        .shadow(
            color: KnotTheme.Elevation.overlayShadow,
            radius: KnotTheme.Elevation.overlayRadius,
            y: KnotTheme.Elevation.overlayY
        )
        .knotAnimation(KnotMotion.modalSpring, value: progress.phase)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 11) {
            statusGlyph

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(KnotTheme.Fonts.sheetTitle)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                Text(verbatim: progress.displayName)
                    .font(KnotTheme.Fonts.small)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if progress.phase == .running, progress.metrics.hasMeasuredProgress {
                Text(verbatim: "\(percent)%")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .monospacedDigit()
            } else if progress.phase == .failure {
                KnotCloseButton(
                    diameter: 20,
                    accessibilityLabel: L10n.t("Close")
                ) {
                    onClose()
                }
            }
        }
    }

    private var statusGlyph: some View {
        ZStack {
            Circle()
                .fill(accent.opacity(0.12))
                .frame(width: 36, height: 36)
            glyph
                .id(progress.phase)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
        .onAppear { startRotationIfNeeded() }
        .onChange(of: progress.phase) { _, _ in startRotationIfNeeded() }
    }

    @ViewBuilder
    private var glyph: some View {
        switch progress.phase {
        case .running:
            ZStack {
                if !reduceMotion {
                    Circle()
                        .trim(from: 0, to: 0.28)
                        .stroke(
                            KnotTheme.Colors.nimbleModified.opacity(0.85),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round)
                        )
                        .frame(width: 32, height: 32)
                        .rotationEffect(.degrees(rotation))
                }
                Image(systemName: "square.and.arrow.down")
                    .font(KnotTheme.Fonts.bodySemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
            }
        case .success:
            Image(systemName: "checkmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(KnotTheme.Colors.nimblePositive)
        case .failure:
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
        }
    }

    private var runningContent: some View {
        VStack(alignment: .leading, spacing: 9) {
            DetailLoadingProgressBar(
                progress: progress.metrics.hasMeasuredProgress ? progress.fraction : nil
            )

            HStack(spacing: 8) {
                Text(verbatim: stageTitle)
                    .font(KnotTheme.Fonts.bodyMedium)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                Spacer(minLength: 8)
                if let detail = progress.metrics.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(KnotTheme.Fonts.captionMono)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentTransition(.opacity)
                }
            }

            HStack(spacing: 5) {
                Image(systemName: "folder")
                    .font(KnotTheme.Fonts.captionMedium)
                Text(verbatim: progress.destination.path)
                    .font(KnotTheme.Fonts.smallMono)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(.tertiary)
            .help(progress.destination.path)

            HStack {
                Spacer(minLength: 0)
                Button(L10n.t("取消")) {
                    onCancel()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
        }
        .transition(.opacity)
    }

    private var successContent: some View {
        VStack(alignment: .leading, spacing: 9) {
            DetailLoadingProgressBar(progress: 1)
            Text(verbatim: L10n.tFormat("已克隆到 %@", progress.destination.path))
                .font(KnotTheme.Fonts.bodyLarge)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
        }
        .transition(.opacity)
    }

    private var failureContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: progress.errorMessage ?? L10n.t("克隆失败"))
                .font(KnotTheme.Fonts.footnoteMono)
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                .fixedSize(horizontal: false, vertical: true)
                .lineLimit(8)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(
                    KnotTheme.Colors.nimbleNegative.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(KnotTheme.Colors.nimbleNegative.opacity(0.22), lineWidth: 0.6)
                )

            HStack(spacing: 8) {
                Button(L10n.t("返回")) {
                    onBack()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))

                Button(L10n.t("上报问题")) {
                    onReport()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))

                Spacer(minLength: 0)

                if progress.canRetry {
                    Button(L10n.t("重试")) {
                        onRetry()
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .compact))
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .transition(.opacity)
    }

    private func startRotationIfNeeded() {
        guard progress.phase == .running, !reduceMotion else { return }
        rotation = 0
        KnotMotion.withMotion(KnotMotion.indeterminate) {
            rotation = 360
        }
    }
}
