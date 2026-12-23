import AppKit
import DesignSystem
import GitKit
import RepoKit
import SwiftUI

/// Menu bar Quick Commit root view. It follows the active project's shared
/// `RepoViewModel`; no second session or commit draft is created.
struct QuickCommitMenuView: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("settings.appearanceMode") private var appearanceMode = AppearanceMode.system.rawValue
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue
    @Environment(\.colorScheme) private var systemColorScheme

    private var appearance: AppearanceMode {
        AppearanceMode(rawValue: appearanceMode) ?? .system
    }

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
    }

    private var effectiveColorScheme: ColorScheme {
        appearance.colorScheme ?? systemColorScheme
    }

    var body: some View {
        Group {
            if appModel.isShowingHome || appModel.viewModel == nil {
                emptyState
            } else if !appModel.gitAvailable {
                gitUnavailableState
            } else if let model = appModel.viewModel {
                QuickCommitPanel(model: model)
                    .id(model.repositoryURL.path)
            } else {
                emptyState
            }
        }
        .frame(width: 320)
        .environment(\.locale, appLocale)
        .preferredColorScheme(appearance.colorScheme)
        .environment(\.colorScheme, effectiveColorScheme)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                    .font(KnotTheme.Fonts.titleMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                Text(L10n.t("Knot Quick Commit"))
                    .font(KnotTheme.Fonts.calloutSemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
            }
            Text(L10n.t("当前没有选中的项目"))
                .font(KnotTheme.Fonts.bodyLargeSemibold)
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
            Text(L10n.t("在主窗口打开或切换一个项目后，即可在菜单栏暂存和提交。"))
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L10n.t("打开主窗口")) {
                    showKnotMainWindow(openWindow: openWindow)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .compact))
            }
        }
        .padding(14)
        .background(KnotTheme.Colors.nimbleBackground)
    }

    private var gitUnavailableState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("Git 不可用"))
                .font(KnotTheme.Fonts.calloutSemibold)
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
            Text(verbatim: AppModel.gitMissingMessage)
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(L10n.t("重试")) {
                    Task { _ = await appModel.bootstrap(force: true) }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                Spacer()
                Button(L10n.t("打开主窗口")) {
                    showKnotMainWindow(openWindow: openWindow)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .compact))
            }
        }
        .padding(14)
        .background(KnotTheme.Colors.nimbleBackground)
    }
}

@MainActor
private func showKnotMainWindow(openWindow: OpenWindowAction) {
    if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "knot.main" }) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return
    }
    openWindow(id: "main")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "knot.main" }) else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Compact menu bar panel bound to the active repository model. All staging,
/// message, amend and busy state is shared with the main window.
struct QuickCommitPanel: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var outcome: QuickCommitOutcome?
    @State private var stageMessage: String?
    @State private var stageNeedsMainWindow = false
    @State private var isSubmitting = false
    @State private var isStaging = false

    private static let maxVisibleRows = 200

    private var hasBlockingState: Bool {
        !model.operation.isIdle
            || !model.conflicts.isEmpty
            || model.isBusy
            || model.activeSyncOperation != nil
            || appModel.isWorkspaceMissing(model.repositoryURL)
    }

    private var writesDisabled: Bool {
        hasBlockingState || isSubmitting || isStaging
    }

    private var blockingMessage: String? {
        if appModel.isWorkspaceMissing(model.repositoryURL) {
            return L10n.t("工作区目录已被移除，请在主窗口刷新或关闭标签。")
        }
        if !model.operation.isIdle {
            return L10n.t("当前正在处理合并/变基等操作，请回主窗口继续。")
        }
        if !model.conflicts.isEmpty {
            return L10n.t("存在冲突文件，请在主窗口解决。")
        }
        if model.isBusy || model.activeSyncOperation != nil {
            return L10n.t("正在处理 Git 操作…")
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(KnotTheme.Colors.nimbleDivider)
            statusSection
            changesSection
            commitSection
            footer
        }
        .background(KnotTheme.Colors.nimbleBackground)
    }

    // MARK: - Header

    private var header: some View {
        let names = appModel.projectDisplayNames(
            for: model.repositoryURL,
            folderName: model.repositoryName,
            serviceName: model.repositoryServiceName
        )
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(verbatim: names.primary)
                        .font(KnotTheme.Fonts.calloutSemibold)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let secondary = names.secondary, !secondary.isEmpty {
                        Text(verbatim: secondary)
                            .font(KnotTheme.Fonts.microMedium)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 5)
                            .frame(height: 15)
                            .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
                    }
                }
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(KnotTheme.Fonts.microSemibold)
                        .foregroundStyle(.secondary)
                    Text(verbatim: model.branch.displayName)
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if model.isLinkedWorktree {
                        Text(L10n.t("工作树"))
                            .font(KnotTheme.Fonts.microMedium)
                            .foregroundStyle(KnotTheme.Colors.nimbleModified)
                            .padding(.horizontal, 5)
                            .frame(height: 15)
                            .background(KnotTheme.Colors.nimbleModified.opacity(0.10), in: Capsule())
                    }
                }
            }
            Spacer(minLength: 4)
            Button {
                showKnotMainWindow(openWindow: openWindow)
            } label: {
                Image(systemName: "macwindow")
                    .font(KnotTheme.Fonts.bodyMedium)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t("打开主窗口"))
            .accessibilityLabel(Text(L10n.t("打开主窗口")))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - Status

    @ViewBuilder
    private var statusSection: some View {
        if let message = blockingMessage {
            HStack(alignment: .top, spacing: 6) {
                if model.isBusy || model.activeSyncOperation != nil {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 12, height: 12)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .padding(.top, 1)
                }
                Text(verbatim: message)
                    .font(KnotTheme.Fonts.caption)
                    .foregroundStyle(model.isBusy ? Color.secondary : KnotTheme.Colors.nimbleNegative)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if !(model.isBusy || model.activeSyncOperation != nil) {
                    Button(L10n.t("主窗口")) {
                        showKnotMainWindow(openWindow: openWindow)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                (model.isBusy ? Color.secondary : KnotTheme.Colors.nimbleNegative).opacity(0.06)
            )
        }
    }

    // MARK: - Changes

    private var changesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.stagedEntries.isEmpty && model.unstagedEntries.isEmpty {
                Text(L10n.t("工作区没有待提交的更改"))
                    .font(KnotTheme.Fonts.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            } else {
                changeGroup(
                    title: L10n.tFormat("已暂存（%d）", model.stagedEntries.count),
                    entries: model.stagedEntries,
                    actionTitle: L10n.t("全部取消暂存"),
                    action: unstageAll
                )
                changeGroup(
                    title: L10n.tFormat("未暂存（%d）", model.unstagedEntries.count),
                    entries: model.unstagedEntries,
                    actionTitle: L10n.t("全部暂存"),
                    action: stageAll
                )
            }
            if let stageMessage, !stageMessage.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(KnotTheme.Fonts.microSemibold)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .padding(.top, 1)
                    Text(verbatim: stageMessage)
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if stageNeedsMainWindow {
                        Button(L10n.t("主窗口")) {
                            showKnotMainWindow(openWindow: openWindow)
                        }
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            }
        }
        .padding(.top, 6)
    }

    private func changeGroup(
        title: String,
        entries: [StatusEntry],
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        let visible = Array(entries.prefix(Self.maxVisibleRows))
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(verbatim: title)
                    .font(KnotTheme.Fonts.microSemibold)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if !entries.isEmpty {
                    Button(actionTitle, action: action)
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                        .disabled(writesDisabled)
                }
            }
            .padding(.horizontal, 12)
            if !entries.isEmpty {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(visible) { entry in
                            changeRow(entry)
                        }
                        if entries.count > visible.count {
                            Text(verbatim: L10n.tFormat("仅显示前 %d 项，请在主窗口查看全部。", visible.count))
                                .font(KnotTheme.Fonts.caption)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 3)
                        }
                    }
                }
                .frame(maxHeight: 58)
                .scrollIndicators(.never)
            }
        }
    }

    private func changeRow(_ entry: StatusEntry) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: entry.changeLabel)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(entry.isConflict ? KnotTheme.Colors.nimbleNegative : KnotTheme.Colors.nimbleModified)
                .frame(width: 12)
            Text(verbatim: entry.path)
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(entry.displayPath)
            Spacer(minLength: 4)
            if entry.kind == .unmerged && !entry.isStaged {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(KnotTheme.Fonts.microSemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    .help(L10n.t("冲突文件请在主窗口处理"))
            } else {
                Button(entry.isStaged ? L10n.t("取消暂存") : L10n.t("暂存")) {
                    toggleStage(entry)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                .disabled(writesDisabled)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 24)
    }

    // MARK: - Commit composer

    private var commitSection: some View {
        QuickCommitComposer(
            model: model,
            gitVersion: appModel.gitVersion,
            writesDisabled: writesDisabled,
            isSubmitting: isSubmitting,
            outcome: outcome,
            onCommit: { pushAfterCommit in commit(pushAfterCommit: pushAfterCommit) },
            onStageAll: { stageAll() },
            onRetryPush: { retryPush() },
            onOpenMain: { showKnotMainWindow(openWindow: openWindow) }
        )
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 6) {
            Button(L10n.t("在主窗口查看")) {
                showKnotMainWindow(openWindow: openWindow)
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            Spacer(minLength: 0)
            if isSubmitting || isStaging {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 9)
    }

    // MARK: - Actions

    private func toggleStage(_ entry: StatusEntry) {
        guard !isStaging, !isSubmitting, !model.isBusy else { return }
        isStaging = true
        stageMessage = nil
        stageNeedsMainWindow = false
        outcome = nil
        Task { @MainActor in
            let result = await model.quickToggleStage(entry)
            handleStageResult(result)
            isStaging = false
        }
    }

    private func stageAll() {
        guard !isStaging, !isSubmitting, !model.isBusy else { return }
        isStaging = true
        stageMessage = nil
        stageNeedsMainWindow = false
        outcome = nil
        Task { @MainActor in
            let result = await model.quickStageAll()
            handleStageResult(result)
            isStaging = false
        }
    }

    private func unstageAll() {
        guard !isStaging, !isSubmitting, !model.isBusy else { return }
        isStaging = true
        stageMessage = nil
        stageNeedsMainWindow = false
        outcome = nil
        Task { @MainActor in
            let result = await model.quickUnstageAll()
            handleStageResult(result)
            isStaging = false
        }
    }

    private func handleStageResult(_ result: QuickStageOutcome) {
        switch result {
        case .completed:
            stageMessage = nil
            stageNeedsMainWindow = false
        case .needsMainWindow(let message):
            stageMessage = message
            stageNeedsMainWindow = true
        case .failed(let message):
            stageMessage = message
            stageNeedsMainWindow = false
        }
    }

    private func commit(pushAfterCommit: Bool) {
        guard !isSubmitting, !model.isBusy else { return }
        isSubmitting = true
        stageMessage = nil
        stageNeedsMainWindow = false
        outcome = nil
        Task { @MainActor in
            let result = await model.performQuickCommit(pushAfterCommit: pushAfterCommit)
            outcome = result
            isSubmitting = false
        }
    }

    private func retryPush() {
        guard !isSubmitting, !model.isBusy else { return }
        isSubmitting = true
        Task { @MainActor in
            let result = await model.retryQuickPush()
            outcome = result
            isSubmitting = false
        }
    }
}


/// Isolated commit composer. The editor keeps a local draft and syncs to the
/// shared RepoViewModel with a short debounce, so typing does not invalidate
/// the whole Quick Commit panel or its staged/unstaged lists per keystroke.
private struct QuickCommitComposer: View {
    @ObservedObject var model: RepoViewModel
    let gitVersion: String
    let writesDisabled: Bool
    let isSubmitting: Bool
    let outcome: QuickCommitOutcome?
    let onCommit: (Bool) -> Void
    let onStageAll: () -> Void
    let onRetryPush: () -> Void
    let onOpenMain: () -> Void

    @State private var draftMessage = ""
    @State private var didInitialize = false
    @State private var syncTask: Task<Void, Never>?

    private var trimmedDraft: String {
        draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canCommit: Bool {
        !trimmedDraft.isEmpty
            && !model.stagedEntries.isEmpty
            && model.conflicts.isEmpty
            && !writesDisabled
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            editor
            optionsRow
            stageHint
            actionRow
            if let outcome {
                outcomeBanner(outcome)
            }
        }
        .onAppear {
            guard !didInitialize else { return }
            didInitialize = true
            draftMessage = model.commitMessage
        }
        .onDisappear {
            syncTask?.cancel()
            syncTask = nil
            if didInitialize, model.commitMessage != draftMessage {
                model.commitMessage = draftMessage
            }
        }
        .onChange(of: model.commitMessage) { _, newValue in
            guard didInitialize else {
                draftMessage = newValue
                didInitialize = true
                return
            }
            if newValue != draftMessage {
                syncTask?.cancel()
                draftMessage = newValue
            }
        }
        .onChange(of: draftMessage) { _, newValue in
            guard didInitialize, newValue != model.commitMessage else { return }
            scheduleSync(newValue)
        }
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $draftMessage)
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .background(Color.clear)
            if draftMessage.isEmpty {
                Text(L10n.t("提交说明"))
                    .font(KnotTheme.Fonts.caption)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                    .padding(.leading, 5)
                    .padding(.top, 4)
                    .allowsHitTesting(false)
            }
        }
        .padding(5)
        .frame(height: 68)
        .background(
            KnotTheme.Colors.nimbleCardBackground,
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
        )
    }

    private var optionsRow: some View {
        HStack(spacing: 6) {
            Button {
                model.amendLastCommit.toggle()
            } label: {
                HStack(spacing: 5) {
                    StageCheckbox(isOn: model.amendLastCommit, size: 14)
                    Text(L10n.t("Amend last commit"))
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(writesDisabled)
            Spacer(minLength: 4)
            if !model.stagedEntries.isEmpty {
                Text(verbatim: L10n.tFormat("%d 个已暂存文件", model.stagedEntries.count))
                    .font(KnotTheme.Fonts.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private var stageHint: some View {
        if model.stagedEntries.isEmpty,
           !model.unstagedEntries.isEmpty,
           model.conflicts.isEmpty,
           !writesDisabled {
            HStack(spacing: 6) {
                Text(L10n.t("先暂存要提交的文件"))
                    .font(KnotTheme.Fonts.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button(L10n.t("暂存全部")) { onStageAll() }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                    .disabled(writesDisabled)
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: 6) {
            Button(L10n.t("提交")) { submit(pushAfterCommit: false) }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .frame(maxWidth: .infinity)
                .disabled(!canCommit || isSubmitting)
            Button(L10n.t("提交并推送")) { submit(pushAfterCommit: true) }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                .frame(maxWidth: .infinity)
                .disabled(!canCommit || isSubmitting)
        }
    }

    @ViewBuilder
    private func outcomeBanner(_ outcome: QuickCommitOutcome) -> some View {
        if outcome.committed {
            if outcome.pushAttempted, outcome.pushed == true {
                resultRow(
                    icon: "checkmark.circle.fill",
                    color: KnotTheme.Colors.nimblePositive,
                    message: L10n.t("已提交并推送")
                )
            } else if outcome.pushAttempted, outcome.pushed == false {
                VStack(alignment: .leading, spacing: 5) {
                    resultRow(
                        icon: "exclamationmark.triangle.fill",
                        color: KnotTheme.Colors.nimbleNegative,
                        message: L10n.tFormat("已提交，但推送失败：%@", outcome.errorMessage ?? L10n.t("未知错误"))
                    )
                    HStack(spacing: 6) {
                        Button(L10n.t("重试推送")) { onRetryPush() }
                            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                            .disabled(writesDisabled)
                        IssueReportButton(
                            operation: L10n.t("快捷提交并推送"),
                            errorText: outcome.errorMessage ?? L10n.t("未知错误"),
                            repositoryPath: model.repositoryURL.path,
                            branchName: model.branch.displayName,
                            gitVersion: gitVersion
                        )
                        Spacer(minLength: 0)
                        Button(L10n.t("在主窗口查看")) { onOpenMain() }
                            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                    }
                }
            } else {
                resultRow(
                    icon: "checkmark.circle.fill",
                    color: KnotTheme.Colors.nimblePositive,
                    message: outcome.commitOID.map { L10n.tFormat("已提交：%@", String($0.prefix(7))) } ?? L10n.t("已提交")
                )
            }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                resultRow(
                    icon: "xmark.circle.fill",
                    color: KnotTheme.Colors.nimbleNegative,
                    message: L10n.tFormat("提交失败：%@", outcome.errorMessage ?? L10n.t("未知错误"))
                )
                HStack(spacing: 6) {
                    IssueReportButton(
                        operation: L10n.t("快捷提交"),
                        errorText: outcome.errorMessage ?? L10n.t("未知错误"),
                        repositoryPath: model.repositoryURL.path,
                        branchName: model.branch.displayName,
                        gitVersion: gitVersion
                    )
                    Button(L10n.t("在主窗口查看")) { onOpenMain() }
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
            }
        }
    }

    private func resultRow(icon: String, color: Color, message: String) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Image(systemName: icon)
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(color)
                .padding(.top, 1)
            Text(verbatim: message)
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            color.opacity(0.07),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
        )
    }

    private func submit(pushAfterCommit: Bool) {
        guard canCommit, !isSubmitting else { return }
        flushDraft()
        onCommit(pushAfterCommit)
    }

    private func scheduleSync(_ value: String) {
        syncTask?.cancel()
        syncTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            if model.commitMessage != value {
                model.commitMessage = value
            }
        }
    }

    private func flushDraft() {
        syncTask?.cancel()
        syncTask = nil
        if model.commitMessage != draftMessage {
            model.commitMessage = draftMessage
        }
    }
}
