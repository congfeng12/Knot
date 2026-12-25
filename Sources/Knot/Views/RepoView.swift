import AppKit
import DesignSystem
import SwiftUI

/// Main repository window, mirroring Nimble's structure:
/// sidebar (240) + one main area that switches between History and Changes.
struct RepoView: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel
    @EnvironmentObject private var shortcutStore: ShortcutStore
    @AppStorage("settings.tooltips") private var tooltipsEnabled = true
    @AppStorage("settings.showTabBar") private var showTabBar = true
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    /// The project strip has no home control of its own. Keep a single home
    /// button in the toolbar and show it only when that strip is hidden.
    private var showsProjectColumn: Bool {
        showTabBar && (!appModel.tabs.isEmpty || !appModel.isShowingHome)
    }

    /// 分支列收起时窗口工具栏会把项目标题吸附到项目列上方；补偿项目列宽度后，
    /// 让标题保持与历史/变更详情列左边缘对齐。
    private var collapsedTitleLeadingInset: CGFloat {
        if showsProjectColumn, columnVisibility == .detailOnly {
            return max(0, KnotTheme.Metrics.sidebarWidth - 132)
        }
        return 0
    }

    private var appLocale: Locale {
        (AppLanguage(rawValue: appLanguage) ?? .english).locale
    }

    private func toolbarTitle(_ key: String, action: ShortcutAction) -> String {
        let base = L10n.t(key)
        guard let label = shortcutStore.shortcut(for: action)?.displayString else { return base }
        return "\(base) (\(label))"
    }

    var body: some View {
        let _ = appLanguage
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 220, ideal: KnotTheme.Metrics.sidebarWidth, max: 360)
        } detail: {
            MainAreaView(model: model)
                .navigationTitle("")
                .toolbar { toolbarContent }
                .overlay(alignment: .top) {
                    VStack(spacing: 8) {
                        if model.showCommandPalette {
                            CommandPaletteView(model: model)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                        if let panel = model.syncPanel {
                            SyncProgressPopup(model: model, panel: panel)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                        if let notice = model.undoNotice {
                            UndoNoticePopup(model: model, notice: notice)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                        if let notice = model.copyNotice {
                            CopyNoticePopup(model: model, notice: notice)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .padding(.top, 10)
                }
                .onChange(of: appModel.toolbarHint) { _, hint in
                    ToolbarHintPanel.shared.update(tooltipsEnabled ? hint : nil)
                }
                .onDisappear {
                    ToolbarHintPanel.shared.update(nil)
                }
                .onChange(of: model.section) { _, _ in
                    appModel.toolbarHint = nil
                }
                .onAppear {
                    appModel.toolbarHint = nil
                }
                .onReceive(NotificationCenter.default.publisher(for: .knotToggleSidebar)) { _ in
                    toggleSidebar()
                }
                .alert("Error", isPresented: errorBinding, presenting: model.errorMessage) { message in
                    Button(L10n.t("上报问题")) {
                        reportIssue(message)
                    }
                    Button("OK", role: .cancel) {}
                } message: { message in
                    Text(message)
                }
                .confirmationDialog(
                    L10n.t("工作区有未提交改动"),
                    isPresented: Binding(
                        get: { model.pullConfirmation != nil },
                        set: { if !$0 { model.dismissPullConfirmation() } }
                    ),
                    titleVisibility: .visible
                ) {
                    Button(L10n.t("暂存改动并拉取")) {
                        model.confirmPullWithAutostash()
                    }
                    Button(L10n.t("取消"), role: .cancel) {
                        model.dismissPullConfirmation()
                    }
                } message: {
                    if let confirmation = model.pullConfirmation {
                        Text(L10n.tFormat("%@ 有 %d 个未提交的改动。", confirmation.branchName, confirmation.dirtyPaths.count))
                    }
                }
        }
        .overlay(BranchSidebarResizeHandleOverlay())
        .background(ToolbarSystemChromeRemover())
        .environment(\.locale, appLocale)
        .onAppear {
            appModel.isSidebarVisible = columnVisibility != .detailOnly
        }
        .onChange(of: columnVisibility) { _, newValue in
            appModel.isSidebarVisible = newValue != .detailOnly
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )
    }

    private func reportIssue(_ message: String) {
        IssueReportCenter.shared.report(
            errorText: message,
            context: IssueReportContext(
                operation: L10n.t("仓库操作"),
                repositoryPath: model.repositoryURL.path,
                branchName: model.branch.displayName,
                gitVersion: appModel.gitVersion
            )
        )
    }

    private func toggleSidebar() {
        let next: NavigationSplitViewVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
        KnotMotion.withMotion(KnotMotion.panel) {
            columnVisibility = next
            appModel.isSidebarVisible = next != .detailOnly
        }
    }

    // MARK: - Toolbar (Nimble order: sidebar · title · mode · branch · merge · sync)

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        // NavigationSplitView already contributes the single sidebar
        // show/hide item. Do not add a second custom one here.
        ToolbarItem(placement: .navigation) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        model.loadProjectDetail()
                    } label: {
                        Text(model.repositoryName)
                            .font(KnotTheme.Fonts.title)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("查看项目详情"))
                    .accessibilityLabel(Text(L10n.t("项目详情")))
                    Text(model.branch.displayName)
                        .font(KnotTheme.Fonts.small)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            _ = model.copyBranchName()
                        }
                        .help(L10n.t("Copy branch name"))
                        .accessibilityLabel(Text(L10n.t("Copy branch name")))
                }
                .frame(minWidth: 0, maxWidth: 220, alignment: .leading)
            }
            .padding(.leading, 6 + self.collapsedTitleLeadingInset)
        }
        .knotToolbarSurface()

        if #available(macOS 26.0, *) {
            ToolbarSpacer(.flexible)
        }

        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: ToolbarMetrics.groupSpacing) {
                if !showsProjectColumn {
                    // A single toolbar action still needs the same capsule
                    // silhouette and hit target as the multi-button groups.
                    ToolbarGroupCapsule {
                        ToolbarGlyphButton(
                            title: L10n.t("回到首页"),
                            detail: L10n.t("进入软件首页")
                        ) {
                            appModel.showHome()
                        } label: {
                            Image(systemName: "house")
                                .font(KnotTheme.Fonts.titleMedium)
                                .foregroundStyle(.secondary)
                                .frame(width: 16, height: 16)
                                .accessibilityHidden(true)
                        }
                    }
                }

                if model.section == .history {
                    ToolbarGroupCapsule {
                        HistoryBranchFilterControl(model: model)
                    }
                }

                ViewModeControl(model: model)

                ToolbarGroupCapsule {
                    ToolbarGlyphButton(
                        title: L10n.t("新建分支"),
                        detail: L10n.t("从当前提交创建一个新分支，并立即切换过去。"),
                        isSelected: appModel.showNewBranchSheet
                    ) {
                        appModel.showNewBranchSheet = true
                    } label: {
                        BranchPlusGlyph(color: .primary)
                    }
                    ToolbarGlyphButton(
                        title: L10n.t("合并分支"),
                        detail: L10n.t("把本地或远端分支合并进当前分支，可选择是否留在当前分支。"),
                        isSelected: appModel.showMergeSheet
                    ) {
                        appModel.showMergeSheet = true
                    } label: {
                        BranchArrowGlyph(color: .primary)
                    }
                    .disabled(model.isBusy)
                }

                ToolbarGroupCapsule {
                    ToolbarGlyphButton(
                        title: self.toolbarTitle("获取远端更新", action: .fetch),
                        detail: L10n.t("下载远端的分支和提交，但不会改动本地分支和工作区。"),
                        isSelected: model.activeSyncOperation == .fetch,
                        isEnabled: !model.isBusy
                    ) {
                        model.startFetch()
                    } label: {
                        if model.activeSyncOperation == .fetch {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 12, height: 12)
                        } else {
                            FetchGlyph(color: .primary)
                        }
                    }
                    ToolbarGlyphButton(
                        title: self.toolbarTitle("拉取", action: .pull),
                        detail: L10n.t("获取远端更新并合并到当前分支，工作区有未提交改动时会先提示。"),
                        isSelected: model.activeSyncOperation == .pull,
                        isEnabled: !model.isBusy
                    ) {
                        model.startPull()
                    } label: {
                        if model.activeSyncOperation == .pull {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 12, height: 12)
                        } else {
                            PullGlyph(color: .primary)
                        }
                    }
                    ToolbarGlyphButton(
                        title: self.toolbarTitle("推送", action: .push),
                        detail: L10n.t("把本地已提交的内容推送到远端对应分支。"),
                        isSelected: model.activeSyncOperation == .push,
                        isEnabled: !model.isBusy
                    ) {
                        model.startPush()
                    } label: {
                        if model.activeSyncOperation == .push {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 12, height: 12)
                        } else {
                            PushGlyph(color: .primary)
                        }
                    }
                }
            }
        }
        .knotToolbarSurface()
    }
}

// MARK: - Main area

private struct MainAreaView: View {
    @ObservedObject var model: RepoViewModel
    @AppStorage("settings.hideCommitBox") private var hideCommitBox = false
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue

    var body: some View {
        switch model.section {
        case .history:
            HistoryView(model: model)
                .background(KnotTheme.Colors.nimbleBackground)
        case .changes:
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ChangesListView(model: model)
                        .frame(width: KnotTheme.Metrics.changesWidth)
                    DiffDetailView(model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(KnotTheme.Colors.nimbleBackground)
                }
                .frame(maxHeight: .infinity)
                if !hideCommitBox {
                    Rectangle()
                        .fill(KnotTheme.Colors.nimbleDivider)
                        .frame(height: 1)
                    CommitBar(model: model)
                }
            }
        }
    }
}

// MARK: - Toolbar pieces

/// Compact floating popup used by Fetch/Pull/Push. While running or after a
/// success it stays small and shows a circular progress ring; only a failed
/// operation expands to reveal Git's error output.
private struct SyncProgressPopup: View {
    @ObservedObject var model: RepoViewModel
    @EnvironmentObject private var appModel: AppModel
    let panel: RepoViewModel.SyncState

    private var isExpanded: Bool { panel.phase == .failure }

    private var reportErrorText: String {
        if !panel.results.isEmpty {
            return panel.results.map { result in
                let prefix: String
                switch result.tone {
                case .success: prefix = "[成功]"
                case .skipped: prefix = "[跳过]"
                case .failure: prefix = "[失败]"
                }
                let detail = result.detail.map { "：\($0)" } ?? ""
                return "\(prefix) \(result.branch)\(detail)"
            }.joined(separator: "\n")
        }
        return panel.detail ?? panel.message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isExpanded ? 10 : 0) {
            HStack(spacing: 10) {
                SyncProgressRing(
                    phase: panel.phase,
                    fraction: panel.fraction,
                    operation: panel.operation
                )
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: panel.heading)
                        .font(KnotTheme.Fonts.calloutLargeSemibold)
                        .foregroundStyle(.primary)
                        .lineLimit(isExpanded ? 2 : 1)
                    Text(verbatim: panel.message)
                        .font(KnotTheme.Fonts.small)
                        .foregroundStyle(panel.phase == .failure ? KnotTheme.Colors.nimbleNegative : .secondary)
                        .lineLimit(isExpanded ? 2 : 1)
                }

                Spacer(minLength: 6)

                if panel.phase == .running {
                    Button {
                        model.cancelActiveSync()
                    } label: {
                        Text(L10n.t("取消"))
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                    .accessibilityLabel(Text(L10n.t("取消")))
                }

                KnotCloseButton(
                    diameter: 20,
                    accessibilityLabel: L10n.t("Close")
                ) {
                    model.dismissSyncPanel()
                }
            }

            if isExpanded {
                KnotDivider()
                if !panel.results.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(panel.results) { result in
                                syncResultRow(result)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(7)
                    }
                    .frame(minHeight: 36, maxHeight: 168)
                    .background(
                        KnotTheme.Colors.nimbleNegative.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    )
                } else if let detail = panel.detail {
                    ScrollView {
                        Text(verbatim: detail)
                            .font(KnotTheme.Fonts.footnoteMono)
                            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 36, maxHeight: 126)
                    .padding(7)
                    .background(
                        KnotTheme.Colors.nimbleNegative.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    )
                }

                HStack(spacing: 8) {
                    IssueReportButton(
                        operation: L10n.tFormat("同步操作：%@", panel.heading),
                        errorText: reportErrorText,
                        repositoryPath: model.repositoryURL.path,
                        branchName: model.branch.displayName,
                        gitVersion: appModel.gitVersion,
                        extraInfo: ["结果摘要": panel.message]
                    )
                    Spacer()
                    Button {
                        model.dismissSyncPanel()
                    } label: {
                        Text(L10n.t("Done"))
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(12)
        .frame(width: isExpanded ? 420 : 300, alignment: .leading)
        .knotPopoverSurface()
        .knotAnimation(KnotMotion.panel, value: panel.phase)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "\(panel.heading): \(panel.message)"))
    }

    @ViewBuilder
    private func syncResultRow(_ result: RepoViewModel.SyncResultLine) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: resultIcon(result.tone))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(resultColor(result.tone))
                .frame(width: 13, height: 15)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: result.branch)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail = result.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(KnotTheme.Fonts.footnoteMono)
                        .foregroundStyle(
                            result.tone == .failure
                                ? KnotTheme.Colors.nimbleNegative
                                : .secondary
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func resultIcon(_ tone: RepoViewModel.SyncResultTone) -> String {
        switch tone {
        case .success: return "checkmark.circle.fill"
        case .skipped: return "minus.circle"
        case .failure: return "xmark.octagon.fill"
        }
    }

    private func resultColor(_ tone: RepoViewModel.SyncResultTone) -> Color {
        switch tone {
        case .success: return KnotTheme.Colors.nimblePositive
        case .skipped: return .secondary
        case .failure: return KnotTheme.Colors.nimbleNegative
        }
    }
}

/// Transient confirmation after a discard/reset with a one-click undo action.
private struct UndoNoticePopup: View {
    @ObservedObject var model: RepoViewModel
    let notice: RepoViewModel.UndoNotice

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .font(KnotTheme.Fonts.sheetTitle)
                .foregroundStyle(KnotTheme.Colors.nimbleModified)
            Text(verbatim: notice.title)
                .font(KnotTheme.Fonts.calloutMedium)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Button(L10n.t("撤销")) {
                Task { await model.undoLastDestructiveAction() }
            }
            .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .compact))
            .disabled(model.isBusy)
            KnotCloseButton(
                diameter: 20,
                accessibilityLabel: L10n.t("Close")
            ) {
                model.dismissUndoNotice()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .knotPopoverSurface()
    }
}

/// Confirmation card shown after copying a branch name. It matches the sync
/// popup's silhouette and disappears on its own after two seconds, while the
/// close button lets people dismiss it immediately.
private struct CopyNoticePopup: View {
    @ObservedObject var model: RepoViewModel
    let notice: RepoViewModel.CopyNotice

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(KnotTheme.Colors.actionPrimary.opacity(0.12))
                Image(systemName: "doc.on.doc")
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                    .foregroundStyle(KnotTheme.Colors.actionPrimary)
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("Branch name copied"))
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                    .foregroundStyle(.primary)
                Text(verbatim: notice.branchName)
                    .font(KnotTheme.Fonts.small)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            KnotCloseButton(
                diameter: 20,
                accessibilityLabel: L10n.t("Close")
            ) {
                model.dismissCopyNotice()
            }
        }
        .padding(12)
        .frame(width: 300, alignment: .leading)
        .knotPopoverSurface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "\(L10n.t("Branch name copied")): \(notice.branchName)"))
    }
}

/// Circular progress with a determinate arc when Git reports a percentage,
/// and an indeterminate rotating arc otherwise. The center icon identifies
/// the operation, while success/failure swap the ring to a status color.
private struct SyncProgressRing: View {
    let phase: RepoViewModel.SyncPhase
    let fraction: Double?
    let operation: RepoViewModel.SyncOperation

    @State private var rotation: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle()
                .stroke(KnotTheme.Colors.nimbleCardBorder, lineWidth: 2.5)

            if phase == .running {
                if let fraction {
                    Circle()
                        .trim(from: 0, to: max(0.035, min(fraction, 1)))
                        .stroke(
                            ringColor,
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .knotAnimation(KnotMotion.progress, value: fraction)
                } else {
                    Circle()
                        .trim(from: 0, to: 0.28)
                        .stroke(
                            ringColor,
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                        )
                        .rotationEffect(.degrees(rotation))
                        .onAppear { startIndeterminateRotation() }
                        .onChange(of: phase) { _, _ in startIndeterminateRotation() }
                        .onChange(of: fraction) { _, _ in startIndeterminateRotation() }
                        .onChange(of: reduceMotion) { _, _ in startIndeterminateRotation() }
                }
            } else {
                Circle()
                    .stroke(
                        ringColor,
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )
            }

            centerContent
        }
    }

    private func startIndeterminateRotation() {
        guard phase == .running, fraction == nil, !reduceMotion else { return }
        rotation = 0
        KnotMotion.withMotion(KnotMotion.indeterminate) {
            rotation = 360
        }
    }

    @ViewBuilder
    private var centerContent: some View {
        switch phase {
        case .running:
            if let fraction {
                Text(verbatim: "\(Int((fraction * 100).rounded()))%")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ringColor)
            } else {
                Image(systemName: operationSymbol)
                    .font(KnotTheme.Fonts.bodySemibold)
                    .foregroundStyle(ringColor)
            }
        case .success:
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(ringColor)
        case .failure:
            Image(systemName: "exclamationmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(ringColor)
        case .cancelled:
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(ringColor)
        }
    }

    private var operationSymbol: String {
        switch operation {
        case .fetch: return "arrow.down"
        case .pull: return "arrow.down.to.line"
        case .push: return "arrow.up"
        }
    }

    private var ringColor: Color {
        switch phase {
        case .running: return KnotTheme.Colors.nimbleModified
        case .success: return KnotTheme.Colors.nimblePositive
        case .failure: return KnotTheme.Colors.nimbleNegative
        case .cancelled: return .secondary
        }
    }
}

/// Two-segment control matching Nimble's View switcher.
///
/// The outer surface is a white, hairline-bordered capsule. The selected
/// segment is a soft grey pill; hovering an unselected segment adds a very
/// light wash, and pressing scales the label slightly.
private struct ViewModeControl: View {
    @ObservedObject var model: RepoViewModel
    @StateObject private var press = ToolbarGroupPressState()

    var body: some View {
        HStack(spacing: ToolbarMetrics.buttonSpacing) {
            ViewModeSegment(
                isSelected: model.section == .changes,
                width: ToolbarMetrics.buttonWidth,
                title: L10n.t("变更"),
                detail: L10n.t("查看工作区与暂存区的文件改动，可逐个文件暂存或提交。"),
                accessibility: "Changes"
            ) {
                KnotMotion.withMotion(KnotMotion.quick) { model.section = .changes }
            } label: {
                Text("\(model.snapshot.status.entries.count)")
                    .font(KnotTheme.Fonts.bodySemibold)
            }

            ViewModeSegment(
                isSelected: model.section == .history,
                width: ToolbarMetrics.buttonWidth,
                title: L10n.t("历史"),
                detail: L10n.t("查看提交记录、分支合并线，点击提交可展开改动文件与详情。"),
                accessibility: "History"
            ) {
                KnotMotion.withMotion(KnotMotion.quick) { model.section = .history }
            } label: {
                HistoryGraphGlyph(color: .primary)
            }
        }
        .padding(ToolbarMetrics.groupPadding)
        .background(
            Capsule()
                .fill(press.isPressed ? KnotTheme.Colors.nimbleControlFill : KnotTheme.Colors.nimbleCardBackground)
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    press.isPressed ? KnotTheme.Colors.nimblePressedFill : KnotTheme.Colors.nimbleCardBorder,
                    lineWidth: 0.6
                )
        )
        .shadow(
            color: press.isPressed ? KnotTheme.Elevation.toolbarPressedShadow : KnotTheme.Elevation.toolbarShadow,
            radius: press.isPressed ? 0.5 : 1,
            y: 0.5
        )
        .scaleEffect(press.isPressed ? 0.985 : 1)
        .knotAnimation(KnotMotion.press, value: press.isPressed)
        .environment(\.toolbarGroupPress, press)
    }
}

/// A compact icon toggle in the History toolbar: restrict the graph to commits
/// reachable from the checked-out branch. It shares the exact 34×30 footprint
/// of every other toolbar button; the green dot and selected wash show its on
/// state without widening the group.
private struct HistoryBranchFilterControl: View {
    @ObservedObject var model: RepoViewModel

    private var detail: String {
        model.branch.isDetached
            ? L10n.t("当前处于 detached HEAD，无法按分支筛选。")
            : L10n.t("History 只保留当前分支可达的提交，隐藏其他分支的记录。")
    }

    var body: some View {
        ToolbarGlyphButton(
            title: L10n.t("只看当前分支"),
            detail: detail,
            isSelected: model.historyCurrentBranchOnly,
            isEnabled: !model.branch.isDetached
        ) {
            Task { await model.setHistoryCurrentBranchOnly(!model.historyCurrentBranchOnly) }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                BranchGlyph(
                    color: model.historyCurrentBranchOnly
                        ? KnotTheme.Colors.nimblePositive
                        : Color(nsColor: .secondaryLabelColor)
                )
                .frame(width: 16, height: 16)

                if model.historyCurrentBranchOnly {
                    Circle()
                        .fill(KnotTheme.Colors.nimblePositive)
                        .frame(width: 4.5, height: 4.5)
                        .offset(x: 1, y: 1)
                }
            }
            .frame(width: 16, height: 16)
        }
        .accessibilityValue(Text(L10n.t(model.historyCurrentBranchOnly ? "开启" : "关闭")))
    }
}

private struct ViewModeSegment<Label: View>: View {
    let isSelected: Bool
    let width: CGFloat
    let title: String
    let detail: String
    let accessibility: LocalizedStringKey
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var isHovered = false
    @State private var hintTask: Task<Void, Never>?
    @State private var anchor: CGRect = .zero
    @Environment(\.toolbarGroupPress) private var groupPress
    @EnvironmentObject private var appModel: AppModel
    @AppStorage("settings.tooltips") private var tooltipsEnabled = true

    private var hintID: String { "mode-\(accessibility)" }

    var body: some View {
        Button {
            appModel.toolbarHint = nil
            action()
        } label: {
            label
                .frame(width: width, height: ToolbarMetrics.buttonHeight)
                .contentShape(Rectangle())
                .background(Capsule().fill(fill))
        }
        .buttonStyle(
            PressReportingButtonStyle { pressed in
                groupPress?.set(pressed, id: hintID)
            }
        )
        .background(ToolbarAnchorReader { anchor = $0 })
        .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.78))
        .onHover { inside in
            isHovered = inside
            updateHint(inside)
        }
        .onDisappear {
            hintTask?.cancel()
            dismissHint()
        }
        .knotHoverAnimation(isHovered)
        .accessibilityLabel(Text(accessibility))
    }

    private func updateHint(_ inside: Bool) {
        hintTask?.cancel()
        guard inside, tooltipsEnabled else {
            dismissHint()
            return
        }
        let hint = ToolbarHint(
            id: hintID,
            title: title,
            detail: detail,
            anchor: anchor == .zero ? ToolbarHint.cursorAnchor() : anchor
        )
        hintTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: ToolbarHintTiming.delayNanoseconds)
            guard !Task.isCancelled else { return }
            appModel.toolbarHint = hint
        }
    }

    private func dismissHint() {
        guard appModel.toolbarHint?.id == hintID else { return }
        appModel.toolbarHint = nil
    }

    private var fill: Color {
        if isSelected { return KnotTheme.Colors.nimbleBranchColumn }
        return isHovered ? KnotTheme.Colors.nimbleProjectColumn : .clear
    }
}

private struct ToolbarGlyphButton<Label: View>: View {
    /// Button name shown as the hint card's headline.
    let title: String
    /// One sentence explaining what the button does.
    let detail: String
    var width: CGFloat = ToolbarMetrics.buttonWidth
    var isSelected = false
    var isEnabled = true
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var isHovered = false
    @State private var hintTask: Task<Void, Never>?
    @State private var anchor: CGRect = .zero
    @Environment(\.toolbarGroupPress) private var groupPress
    @EnvironmentObject private var appModel: AppModel
    @AppStorage("settings.tooltips") private var tooltipsEnabled = true

    private var hintID: String { "toolbar-\(title)" }

    var body: some View {
        Button {
            guard isEnabled else { return }
            appModel.toolbarHint = nil
            action()
        } label: {
            label()
                .frame(width: width, height: ToolbarMetrics.buttonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(
            ToolbarGlyphButtonStyle(
                isHovered: isHovered && isEnabled,
                isSelected: isSelected,
                isEnabled: isEnabled,
                onPressChange: { pressed in
                    groupPress?.set(pressed, id: hintID)
                }
            )
        )
        .background(ToolbarAnchorReader { anchor = $0 })
        .onHover { inside in
            isHovered = inside
            updateHint(inside)
        }
        .onDisappear {
            hintTask?.cancel()
            dismissHint()
        }
        .knotHoverAnimation(isHovered)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(detail))
    }

    private func updateHint(_ inside: Bool) {
        hintTask?.cancel()
        guard inside, tooltipsEnabled else {
            dismissHint()
            return
        }
        let hint = ToolbarHint(
            id: hintID,
            title: title,
            detail: detail,
            anchor: anchor == .zero ? ToolbarHint.cursorAnchor() : anchor
        )
        hintTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: ToolbarHintTiming.delayNanoseconds)
            guard !Task.isCancelled else { return }
            appModel.toolbarHint = hint
        }
    }

    private func dismissHint() {
        guard appModel.toolbarHint?.id == hintID else { return }
        appModel.toolbarHint = nil
    }
}

/// Nimble's `HoverHighlightButtonStyle` equivalent. The outer toolbar groups
/// are capsules, so the hover/selected fill uses the same capsule silhouette
/// instead of an unrelated small rounded rectangle. Colors follow History's
/// row highlight: a soft wash on hover and `nimbleListHighlight` when selected.
private struct ToolbarGlyphButtonStyle: ButtonStyle {
    let isHovered: Bool
    let isSelected: Bool
    var isEnabled = true
    var onPressChange: (Bool) -> Void = { _ in }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in
                onPressChange(pressed)
            }
            .background(
                Capsule()
                    .fill(fill(isPressed: configuration.isPressed))
            )
            .opacity(
                (isEnabled || isSelected)
                    ? (configuration.isPressed ? 0.92 : 1)
                    : 0.42
            )
            .knotPressAnimation(configuration.isPressed)
    }

    private func fill(isPressed: Bool) -> Color {
        if isSelected || isPressed {
            return KnotTheme.Colors.nimbleSelection
        }
        return isHovered
            ? KnotTheme.Colors.nimbleHoverFill
            : .clear
    }
}

/// Hides the macOS 26 shared Liquid Glass capsule that the system otherwise
/// draws around every toolbar item. Knot's own capsules are the only surfaces
/// we want, matching Nimble's flat toolbar.
private extension ToolbarContent {
    @ToolbarContentBuilder
    func knotToolbarSurface() -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            self.sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

/// macOS 26 wraps every custom toolbar item in its own white capsule even after
/// `sharedBackgroundVisibility` hides the shared glass. Clearing the matching
/// `NSToolbarItem.isBordered` flag removes that last system bezel so Knot's own
/// capsules match Nimble's flat toolbar exactly.
private struct ToolbarSystemChromeRemover: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ChromeRemovalView() }
    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? ChromeRemovalView)?.refreshChrome()
    }
}

private final class ChromeRemovalView: NSView {
    private var lastSignature = ""
    private var delayedRefresh: DispatchWorkItem?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        lastSignature = ""
        refreshChrome()
    }

    deinit {
        delayedRefresh?.cancel()
    }

    func refreshChrome() {
        guard let window else { return }
        let toolbar = window.toolbar
        if let toolbar {
            for item in toolbar.items where item.isBordered {
                item.isBordered = false
            }
            if toolbar.showsBaselineSeparator { toolbar.showsBaselineSeparator = false }
            // Knot draws its own header controls, so the stock "icon and text /
            // icon only" context menu would only fight the design. Force icon-only
            // and drop the menu the toolbar installs on its background view.
            if toolbar.displayMode != .iconOnly { toolbar.displayMode = .iconOnly }
            if toolbar.allowsUserCustomization { toolbar.allowsUserCustomization = false }
        }
        let itemSignature = toolbar?.items.map(\.itemIdentifier.rawValue).joined(separator: ",") ?? ""
        let signature = "\(ObjectIdentifier(window))|\(toolbar.map { String(describing: ObjectIdentifier($0)) } ?? "")|\(itemSignature)"
        guard signature != lastSignature else { return }
        lastSignature = signature
        if let content = window.contentView?.superview {
            Self.removeToolbarMenu(in: content)
        }
        // Switching History/Changes can rebuild the private toolbar view just
        // after the item list changes; retry once for that transition only.
        delayedRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let content = self.window?.contentView?.superview else { return }
            Self.removeToolbarMenu(in: content)
        }
        delayedRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// The display-mode menu lives on AppKit's private `NSToolbarView`, so it
    /// has to be cleared from the view tree rather than the `NSToolbar` API.
    private static func removeToolbarMenu(in view: NSView) {
        if String(describing: type(of: view)) == "NSToolbarView" {
            view.menu = nil
        }
        for sub in view.subviews { removeToolbarMenu(in: sub) }
    }

}
