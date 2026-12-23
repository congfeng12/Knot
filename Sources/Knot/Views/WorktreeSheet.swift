import AppKit
import DesignSystem
import GitKit
import PlatformKit
import SwiftUI

/// Worktree management sheet for the active repository. Lists Git worktrees
/// from `git worktree list` on demand and hosts the create-worktree form.
struct WorktreeSheet: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.colorScheme) private var systemColorScheme
    @AppStorage("settings.appearanceMode") private var appearanceMode = AppearanceMode.system.rawValue
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue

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
            if let model = appModel.viewModel {
                WorktreeSheetContent(model: model)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.t("当前没有打开的项目。"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    HStack {
                        Spacer()
                        Button(L10n.t("关闭")) { appModel.dismissWorktreeSheet() }
                            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                            .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(20)
                .frame(width: 620, height: 540, alignment: .topLeading)
                .knotSheetSurface()
            }
        }
        .environment(\.locale, appLocale)
        .preferredColorScheme(appearance.colorScheme)
        .environment(\.colorScheme, effectiveColorScheme)
    }
}

private struct WorktreeSheetContent: View {
    @ObservedObject private var observedModel: RepoViewModel
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.colorScheme) private var systemColorScheme
    @AppStorage("settings.appearanceMode") private var appearanceMode = AppearanceMode.system.rawValue
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue
    @State private var pendingRemoval: GitWorktree?

    init(model: RepoViewModel) {
        self.observedModel = model
    }

    private struct WorktreeRowState: Equatable, Sendable {
        let exists: Bool
        let isCurrent: Bool
    }

    private var model: RepoViewModel? { observedModel }

    @State private var rowStates: [String: WorktreeRowState] = [:]

    private var rowStateKey: String {
        guard let model else { return "" }
        let paths = model.worktrees.map(\.path).joined(separator: "|")
        return "\(model.repositoryURL.path)|\(model.worktreeListRevision)|\(paths)"
    }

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
            if appModel.showWorktreeCreateSheet {
                WorktreeCreateSheet(model: observedModel)
            } else {
                listContent
            }
        }
        .environment(\.locale, appLocale)
        .preferredColorScheme(appearance.colorScheme)
        .environment(\.colorScheme, effectiveColorScheme)
        .task(id: rowStateKey) {
            await loadRowStates()
        }
        .task(id: appModel.showWorktreeCreateSheet) {
            guard !appModel.showWorktreeCreateSheet else { return }
            await appModel.refreshWorktreesForActiveTab()
        }
        .confirmationDialog(
            L10n.t("移除工作树？"),
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingRemoval {
                Button(L10n.t("移除工作树"), role: .destructive) {
                    let path = target.path
                    pendingRemoval = nil
                    Task { await appModel.removeWorktree(path: path) }
                }
                Button(L10n.t("取消"), role: .cancel) {
                    pendingRemoval = nil
                }
            }
        } message: {
            if let target = pendingRemoval {
                Text(removalMessage(for: target))
            }
        }
    }

    // MARK: - List

    private var listContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            KnotDivider()
            if let model {
                if let error = appModel.worktreeActionError ?? model.worktreeError, !error.isEmpty {
                    errorBanner(error, model: model)
                }
                if appModel.isWorktreeOperationRunning || model.isLoadingWorktrees {
                    DetailLoadingCard(
                        title: appModel.isWorktreeOperationRunning
                            ? L10n.t("正在处理工作树操作…")
                            : L10n.t("正在读取工作树列表…")
                    )
                }
                worktreeList(model)
                footer(model)
            } else {
                Text(L10n.t("当前没有打开的项目。"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    Button(L10n.t("关闭")) { appModel.dismissWorktreeSheet() }
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 620, height: 540, alignment: .topLeading)
        .knotSheetSurface()
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(KnotTheme.Colors.nimbleModified.opacity(0.12))
                    .frame(width: 32, height: 32)
                Image(systemName: WorktreeProjectGrouping.systemImage)
                    .font(KnotTheme.Fonts.bodyMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(L10n.t("工作树"))
                        .font(KnotTheme.Fonts.sheetTitle)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    if let model {
                        badge(
                            model.isLinkedWorktree ? L10n.t("Linked 工作树") : L10n.t("主工作区"),
                            color: model.isLinkedWorktree
                                ? KnotTheme.Colors.nimbleModified
                                : KnotTheme.Colors.nimblePositive
                        )
                    }
                }
                if let model {
                    Text(verbatim: model.repositoryName)
                        .font(KnotTheme.Fonts.bodyMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                        .lineLimit(1)
                    Text(verbatim: model.repositoryURL.path)
                        .font(KnotTheme.Fonts.smallMono)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.repositoryURL.path)
                }
            }
            Spacer(minLength: 8)
            KnotCloseButton(
                diameter: 24,
                accessibilityLabel: L10n.t("关闭工作树管理")
            ) {
                appModel.dismissWorktreeSheet()
            }
        }
    }

    private func errorBanner(_ message: String, model: RepoViewModel) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                .padding(.top, 1)
            Text(verbatim: message)
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 6)
            IssueReportButton(
                operation: L10n.t("工作树操作"),
                errorText: message,
                repositoryPath: model.repositoryURL.path,
                branchName: model.branch.displayName,
                gitVersion: appModel.gitVersion
            )
            Button(L10n.t("刷新")) {
                Task {
                    appModel.clearWorktreeActionError()
                    await appModel.refreshWorktreesForActiveTab()
                }
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            Button(L10n.t("关闭提示")) {
                appModel.clearWorktreeActionError()
                Task { await model.refreshWorktrees(showError: false) }
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
        }
        .padding(9)
        .background(
            KnotTheme.Colors.nimbleNegative.opacity(0.07),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
        )
    }

    private func worktreeList(_ model: RepoViewModel) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if model.worktrees.isEmpty {
                    Text(L10n.t("没有可显示的工作树。点击“刷新”重新读取。"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 22)
                } else {
                    ForEach(model.worktrees) { worktree in
                        worktreeRow(worktree, model: model)
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func loadRowStates() async {
        guard let model else {
            rowStates = [:]
            return
        }
        let paths = model.worktrees.map(\.path)
        let currentPath = model.repositoryURL.path
        let states = await Task.detached(priority: .utility) { () -> [String: WorktreeRowState] in
            let resolvedCurrent = URL(fileURLWithPath: currentPath)
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
            var result: [String: WorktreeRowState] = [:]
            for path in paths {
                let resolved = URL(fileURLWithPath: path)
                    .resolvingSymlinksInPath()
                    .standardizedFileURL
                    .path
                result[path] = WorktreeRowState(
                    exists: FileManager.default.fileExists(atPath: path),
                    isCurrent: resolved == resolvedCurrent
                )
            }
            return result
        }.value
        guard !Task.isCancelled else { return }
        rowStates = states
    }

    private func worktreeRow(_ worktree: GitWorktree, model: RepoViewModel) -> some View {
        let rowState = rowStates[worktree.path]
        let isCurrent = rowState?.isCurrent ?? false
        let exists = rowState?.exists ?? true
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: exists ? "folder" : "folder.badge.questionmark")
                    .font(KnotTheme.Fonts.bodyMedium)
                    .foregroundStyle(exists ? KnotTheme.Colors.nimbleModified : KnotTheme.Colors.nimbleNegative)
                    .frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(verbatim: worktree.displayName)
                            .font(KnotTheme.Fonts.calloutSemibold)
                            .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if isCurrent {
                            badge(L10n.t("当前"), color: KnotTheme.Colors.nimbleModified)
                        }
                        if worktree.isMain {
                            badge(L10n.t("主工作区"), color: KnotTheme.Colors.nimblePositive)
                        }
                        if worktree.isDetached {
                            badge(L10n.t("分离 HEAD"), color: KnotTheme.Colors.nimbleGroupOrange)
                        }
                        if worktree.isBare {
                            badge(L10n.t("Bare"), color: KnotTheme.Colors.nimbleTextSecondary)
                        }
                        if worktree.isLocked {
                            badge(L10n.t("已锁定"), color: KnotTheme.Colors.nimbleNegative)
                        }
                        if worktree.isPrunable || !exists {
                            badge(L10n.t("目录缺失"), color: KnotTheme.Colors.nimbleNegative)
                        }
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(KnotTheme.Fonts.microSemibold)
                            .foregroundStyle(.secondary)
                        Text(verbatim: worktree.branchName ?? L10n.t("分离 HEAD"))
                            .font(KnotTheme.Fonts.footnoteMono)
                            .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(verbatim: worktree.path)
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(worktreeHelp(worktree))
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    Button(isCurrent ? L10n.t("已打开") : L10n.t("打开")) {
                        Task { await appModel.openWorktree(path: worktree.path) }
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                    .disabled(appModel.isWorktreeOperationRunning || !exists)

                    if worktree.isRemovable {
                        Button(L10n.t("移除")) {
                            pendingRemoval = worktree
                        }
                        .buttonStyle(KnotCapsuleButtonStyle(.destructive, size: .compact))
                        .disabled(appModel.isWorktreeOperationRunning || model.isBusy || !exists)
                        .help(L10n.t("移除这个工作树（不会删除分支）"))
                    } else if worktree.isLocked {
                        Image(systemName: "lock.fill")
                            .font(KnotTheme.Fonts.caption)
                            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                            .help(L10n.t("工作树已锁定，1.0 不提供解锁或强制移除"))
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(isCurrent ? 1 : 0.72),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
                .strokeBorder(
                    isCurrent ? KnotTheme.Colors.nimbleModified.opacity(0.35) : KnotTheme.Colors.nimbleCardBorder,
                    lineWidth: 0.6
                )
        )
    }

    private func worktreeHelp(_ worktree: GitWorktree) -> String {
        var parts = [worktree.path]
        if let head = worktree.headOID, !head.isEmpty {
            parts.append(String(head.prefix(12)))
        }
        if let reason = worktree.lockReason, !reason.isEmpty {
            parts.append(L10n.tFormat("锁定原因：%@", reason))
        }
        if let reason = worktree.pruneReason, !reason.isEmpty {
            parts.append(L10n.tFormat("失效原因：%@", reason))
        }
        return parts.joined(separator: "\n")
    }

    private func footer(_ model: RepoViewModel) -> some View {
        HStack(spacing: 8) {
            Button(L10n.t("清理失效记录")) {
                Task { await appModel.pruneWorktrees() }
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            .disabled(appModel.isWorktreeOperationRunning || model.isBusy)
            .help(L10n.t("清理目录已不存在的失效工作树记录，不会删除有效目录"))

            Button(L10n.t("刷新")) {
                Task {
                    appModel.clearWorktreeActionError()
                    await appModel.refreshWorktreesForActiveTab()
                }
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            .disabled(appModel.isWorktreeOperationRunning)

            Spacer()

            Button(L10n.t("新建工作树…")) {
                appModel.presentWorktreeCreateSheetFromList()
            }
            .buttonStyle(KnotCapsuleButtonStyle(.primary))
            .disabled(appModel.isWorktreeOperationRunning || model.isBusy || model.repositoryURL.path.isEmpty)

            Button(L10n.t("完成")) { appModel.dismissWorktreeSheet() }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                .keyboardShortcut(.cancelAction)
        }
    }

    private func removalMessage(for worktree: GitWorktree) -> String {
        let branch = worktree.branchName ?? L10n.t("分离 HEAD")
        if appModel.isTabOpen(forPath: worktree.path) {
            return L10n.tFormat(
                "将移除工作树 %@，分支 %@ 不会被删除；对应的已打开项目标签会被关闭。",
                worktree.path,
                branch
            )
        }
        return L10n.tFormat(
            "将移除工作树 %@，分支 %@ 不会被删除。",
            worktree.path,
            branch
        )
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(KnotTheme.Fonts.microMedium)
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(color.opacity(0.10), in: Capsule())
    }
}
