import AppKit
import DesignSystem
import GitKit
import PlatformKit
import SwiftUI

/// Form for creating a linked worktree from an existing local branch or a new
/// branch with an explicit start point. Validation mirrors the GitKit guards
/// so most invalid input is disabled before invoking Git.
struct WorktreeCreateSheet: View {
    private enum BranchMode: String, CaseIterable, Identifiable {
        case existing
        case new

        var id: String { rawValue }
        var title: String {
            switch self {
            case .existing: return L10n.t("现有本地分支")
            case .new: return L10n.t("新建分支")
            }
        }
    }

    private struct StartPointOption: Identifiable {
        let id: String
        let title: String
        let badge: String?
        let value: String
    }

    private enum TargetPathCheckFailure: Equatable, Sendable {
        case exists
        case missingParent
    }

    private enum TargetPathCheck: Equatable {
        case idle
        case checking(path: String)
        case valid(path: String)
        case invalid(path: String, failure: TargetPathCheckFailure)
    }

    private struct OptionsKey: Equatable {
        let hasModel: Bool
        let refsRevision: UInt64
        let worktrees: [GitWorktree]
    }

    @EnvironmentObject private var appModel: AppModel
    @ObservedObject private var observedModel: RepoViewModel
    @State private var mode: BranchMode = .new
    @State private var newBranchName = ""
    @State private var selectedBranch = ""
    @State private var startPointID = "HEAD"
    @State private var targetPath = ""
    @State private var selectedParentPath = ""
    @State private var userEditedPath = false
    @State private var openAfterCreate = true
    @State private var isCreating = false
    @State private var didInitialize = false
    @State private var cachedAvailableBranches: [RefInfo] = []
    @State private var cachedStartPoints: [StartPointOption] = []
    @State private var cachedStartPointsByID: [String: StartPointOption] = [:]
    @State private var cachedLocalBranchNames: Set<String> = []
    @State private var cachedHeadAvailable = false
    @State private var isBranchPickerPresented = false
    @State private var branchSearch = ""
    @State private var isStartPointPickerPresented = false
    @State private var startPointSearch = ""
    @State private var targetPathCheck: TargetPathCheck = .idle
    @State private var targetPathCheckTask: Task<Void, Never>?
    @State private var isRefreshingWorktrees = false
    @State private var hasRefreshedWorktrees = false

    init(model: RepoViewModel) {
        self.observedModel = model
    }

    private var model: RepoViewModel? { observedModel }

    private var currentBranch: String {
        let trimmed = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
        return mode == .new ? trimmed : selectedBranch
    }

    private var mainWorktreePath: String {
        model?.worktrees.first(where: { $0.isMain })?.path ?? model?.repositoryURL.path ?? ""
    }

    private var defaultParentPath: String {
        let main = mainWorktreePath
        guard !main.isEmpty else { return "" }
        return URL(fileURLWithPath: main).deletingLastPathComponent().path
    }

    private var suggestedFolderName: String {
        let repoName = URL(fileURLWithPath: mainWorktreePath).lastPathComponent
        let branch = currentBranch.isEmpty ? "worktree" : currentBranch
        let slug = branch.replacingOccurrences(of: "/", with: "-")
        if repoName.isEmpty { return slug }
        return "\(repoName)-\(slug)"
    }

    private var suggestedTargetPath: String {
        let parent = selectedParentPath.isEmpty ? defaultParentPath : selectedParentPath
        guard !parent.isEmpty else { return "" }
        return (parent as NSString).appendingPathComponent(suggestedFolderName)
    }

    private var availableBranches: [RefInfo] { cachedAvailableBranches }
    private var startPoints: [StartPointOption] { cachedStartPoints }
    private var headAvailable: Bool { cachedHeadAvailable }

    private var selectedStartPoint: StartPointOption? {
        cachedStartPointsByID[startPointID] ?? cachedStartPoints.first
    }

    private var optionsKey: OptionsKey {
        OptionsKey(
            hasModel: model != nil,
            refsRevision: model?.snapshot.refsRevision ?? 0,
            worktrees: model?.worktrees ?? []
        )
    }

    private var trimmedTargetPath: String {
        targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var localTargetPathError: String? {
        let raw = trimmedTargetPath
        guard !raw.isEmpty else { return L10n.t("请输入目标路径。") }
        guard raw.hasPrefix("/") else { return L10n.t("目标路径必须是绝对路径。") }
        guard raw.rangeOfCharacter(from: .controlCharacters) == nil else {
            return L10n.t("目标路径包含非法字符。")
        }
        let standardized = URL(fileURLWithPath: raw).standardizedFileURL.path
        guard standardized != "/" else { return L10n.t("目标路径不能是根目录。") }
        return nil
    }

    private var branchError: String? {
        switch mode {
        case .existing:
            guard !selectedBranch.isEmpty else { return L10n.t("请选择要检出的本地分支。") }
            if let existing = model?.worktree(forBranch: selectedBranch) {
                return L10n.tFormat(
                    "分支 %@ 已在工作树 %@ 中检出。",
                    selectedBranch,
                    existing.path
                )
            }
            return nil
        case .new:
            let name = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return L10n.t("请输入新分支名。") }
            do {
                try BranchName.validate(name)
            } catch {
                return (error as? LocalizedError)?.errorDescription ?? L10n.t("分支名不合法。")
            }
            if cachedLocalBranchNames.contains(name) {
                return L10n.tFormat("本地分支已存在：%@", name)
            }
            guard headAvailable else {
                return L10n.t("当前仓库还没有提交（HEAD 未创建），请先完成首次提交后再创建工作树。")
            }
            guard let start = selectedStartPoint else {
                return L10n.t("请选择有效的起点。")
            }
            if start.value.hasPrefix("-") {
                return L10n.t("起点不能以 - 开头。")
            }
            if start.id == "HEAD" && !headAvailable {
                return L10n.t("当前仓库还没有可用的 HEAD。")
            }
            return nil
        }
    }

    private var targetPathError: String? {
        if let local = localTargetPathError { return local }
        let raw = trimmedTargetPath
        switch targetPathCheck {
        case .valid(let path) where path == raw:
            return nil
        case .invalid(let path, let failure) where path == raw:
            switch failure {
            case .exists:
                return L10n.t("目标路径已存在，请选择一个尚不存在的目录。")
            case .missingParent:
                return L10n.t("目标路径的父目录不存在。")
            }
        case .idle, .checking:
            return L10n.t("正在检查目标路径…")
        case .valid, .invalid:
            return L10n.t("正在检查目标路径…")
        }
    }

    private var canCreate: Bool {
        !isCreating
            && !appModel.isWorktreeOperationRunning
            && hasRefreshedWorktrees
            && !isRefreshingWorktrees
            && branchError == nil
            && targetPathError == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            KnotDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    branchSection
                    if mode == .new {
                        startPointSection
                    }
                    targetSection
                    openAfterCreateRow
                    if let error = appModel.worktreeActionError, !error.isEmpty {
                        errorBanner(error)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.never)
            KnotDivider()
            footer
        }
        .padding(20)
        .frame(width: 540, height: 500, alignment: .topLeading)
        .knotSheetSurface()
        .onAppear {
            refreshOptions()
            initializeIfNeeded()
            scheduleTargetPathCheck()
        }
        .task {
            await refreshWorktreeListBeforeCreation()
        }
        .onDisappear {
            targetPathCheckTask?.cancel()
            targetPathCheckTask = nil
        }
        .onChange(of: optionsKey) { _, _ in
            refreshOptions()
            syncSuggestedPath()
        }
        .onChange(of: mode) { _, newValue in
            if newValue == .existing, selectedBranch.isEmpty {
                selectedBranch = availableBranches.first?.shortName ?? ""
            }
            syncSuggestedPath()
        }
        .onChange(of: newBranchName) { _, _ in syncSuggestedPath() }
        .onChange(of: selectedBranch) { _, _ in syncSuggestedPath() }
        .onChange(of: targetPath) { _, _ in scheduleTargetPathCheck() }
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
                Text(L10n.t("新建工作树"))
                    .font(KnotTheme.Fonts.sheetTitle)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                if let model {
                    Text(verbatim: "\(model.repositoryName) · \(L10n.t("主工作区")): \(mainWorktreePath)")
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(mainWorktreePath)
                }
            }
            Spacer(minLength: 8)
            KnotCloseButton(
                diameter: 24,
                accessibilityLabel: L10n.t("关闭新建工作树")
            ) {
                appModel.dismissWorktreeSheet()
            }
        }
    }

    private var branchSection: some View {
        formSection(L10n.t("分支")) {
            VStack(alignment: .leading, spacing: 8) {
                KnotSegmentedControl(
                    options: BranchMode.allCases.map {
                        KnotSegmentedOption(value: $0, title: $0.title, help: $0.title)
                    },
                    selection: $mode
                )
                if isRefreshingWorktrees {
                    Text(L10n.t("正在读取工作树列表…"))
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.secondary)
                }
                if mode == .existing {
                    let branches = availableBranches
                    if branches.isEmpty {
                        Text(L10n.t("没有可用于新工作树的本地分支；请选择“新建分支”。"))
                            .font(KnotTheme.Fonts.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Button {
                            branchSearch = ""
                            isBranchPickerPresented = true
                        } label: {
                            fieldLabel(
                                selectedBranch.isEmpty ? L10n.t("选择本地分支") : selectedBranch,
                                systemImage: "arrow.triangle.branch"
                            )
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $isBranchPickerPresented, arrowEdge: .bottom) {
                            branchPickerPopover
                        }
                    }
                } else {
                    TextField(L10n.t("新分支名，例如 feature/my-worktree"), text: $newBranchName)
                        .knotFieldSurface()
                        .onSubmit { createIfPossible() }
                }
                if let message = branchError, mode == .new || !selectedBranch.isEmpty {
                    validationMessage(message)
                }
            }
        }
    }

    private var startPointSection: some View {
        formSection(L10n.t("起点")) {
            VStack(alignment: .leading, spacing: 6) {
                if headAvailable {
                    Button {
                        startPointSearch = ""
                        isStartPointPickerPresented = true
                    } label: {
                        fieldLabel(selectedStartPoint?.title ?? "HEAD", systemImage: "arrow.up.to.line")
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $isStartPointPickerPresented, arrowEdge: .bottom) {
                        startPointPickerPopover
                    }
                    if let selected = selectedStartPoint, let badge = selected.badge {
                        Text(verbatim: badge)
                            .font(KnotTheme.Fonts.caption)
                            .foregroundStyle(.tertiary)
                    }
                } else {
                    Text(L10n.t("当前仓库还没有提交（HEAD 未创建），无法从 HEAD 创建新分支工作树。"))
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var filteredBranches: (items: [RefInfo], total: Int) {
        let query = branchSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            return (Array(cachedAvailableBranches.prefix(100)), cachedAvailableBranches.count)
        }
        let matches = cachedAvailableBranches.filter {
            $0.shortName.localizedCaseInsensitiveContains(query)
        }
        return (Array(matches.prefix(100)), matches.count)
    }

    private var filteredStartPoints: (items: [StartPointOption], total: Int) {
        let query = startPointSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            return (Array(cachedStartPoints.prefix(100)), cachedStartPoints.count)
        }
        let matches = cachedStartPoints.filter {
            $0.title.localizedCaseInsensitiveContains(query)
        }
        return (Array(matches.prefix(100)), matches.count)
    }

    private var branchPickerPopover: some View {
        let result = filteredBranches
        return VStack(alignment: .leading, spacing: 8) {
            pickerSearchField(L10n.t("搜索分支"), text: $branchSearch)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if result.items.isEmpty {
                        Text(L10n.t("没有匹配的分支"))
                            .font(KnotTheme.Fonts.bodyLarge)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(result.items) { ref in
                            pickerRow(
                                title: ref.shortName,
                                badge: nil,
                                isSelected: ref.shortName == selectedBranch
                            ) {
                                selectedBranch = ref.shortName
                                isBranchPickerPresented = false
                            }
                        }
                        if result.total > result.items.count {
                            pickerOverflowNote(shown: result.items.count, total: result.total)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(width: 280, height: 220)
        }
        .padding(10)
    }

    private var startPointPickerPopover: some View {
        let result = filteredStartPoints
        return VStack(alignment: .leading, spacing: 8) {
            pickerSearchField(L10n.t("搜索起点"), text: $startPointSearch)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if result.items.isEmpty {
                        Text(L10n.t("没有匹配的起点"))
                            .font(KnotTheme.Fonts.bodyLarge)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(result.items) { option in
                            pickerRow(
                                title: option.title,
                                badge: option.badge,
                                isSelected: option.id == selectedStartPoint?.id
                            ) {
                                startPointID = option.id
                                isStartPointPickerPresented = false
                            }
                        }
                        if result.total > result.items.count {
                            pickerOverflowNote(shown: result.items.count, total: result.total)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(width: 300, height: 240)
        }
        .padding(10)
    }

    private func pickerSearchField(_ placeholder: String, text: Binding<String>) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(KnotTheme.Fonts.smallMedium)
                .foregroundStyle(.tertiary)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(KnotTheme.Fonts.bodyLarge)
        }
        .padding(.horizontal, 8)
        .frame(height: 27)
        .background(
            KnotTheme.Colors.nimbleCardBackground,
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
        )
    }

    private func pickerRow(
        title: String,
        badge: String?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(verbatim: title)
                    .font(KnotTheme.Fonts.callout)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                if let badge {
                    Text(verbatim: badge)
                        .font(KnotTheme.Fonts.microMedium)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .frame(height: 16)
                        .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
                }
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(KnotTheme.Fonts.captionMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleModified)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    .fill(isSelected ? KnotTheme.Colors.nimbleSelection : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pickerOverflowNote(shown: Int, total: Int) -> some View {
        Text(verbatim: L10n.tFormat("仅显示前 %d 个匹配项（共 %d 个）", shown, total))
            .font(KnotTheme.Fonts.caption)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
    }

    private var targetSection: some View {
        formSection(L10n.t("目标路径")) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TextField(
                        L10n.t("工作树目录的绝对路径"),
                        text: Binding(
                            get: { targetPath },
                            set: {
                                targetPath = $0
                                userEditedPath = true
                            }
                        )
                    )
                    .knotFieldSurface()
                    .onSubmit { createIfPossible() }

                    Button(L10n.t("选择父目录…")) { chooseParentDirectory() }
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
                if let message = targetPathError {
                    validationMessage(message)
                } else if !targetPath.isEmpty {
                    Text(verbatim: L10n.tFormat("将创建目录：%@", targetPath))
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .help(targetPath)
                }
            }
        }
    }

    private var openAfterCreateRow: some View {
        Button {
            openAfterCreate.toggle()
        } label: {
            HStack(spacing: 8) {
                StageCheckbox(isOn: openAfterCreate, size: 16)
                Text(L10n.t("创建后在项目标签中打开"))
                    .font(KnotTheme.Fonts.bodyMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if appModel.isWorktreeOperationRunning || isRefreshingWorktrees {
                ProgressView()
                    .controlSize(.small)
            }
            Spacer()
            Button(L10n.t("取消")) {
                if appModel.worktreeCreateFromList {
                    appModel.dismissWorktreeCreateSheet()
                } else {
                    appModel.dismissWorktreeSheet()
                }
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)
            .disabled(isCreating)
            Button(L10n.t("创建工作树")) { createIfPossible() }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
        }
    }

    private func formSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
                .font(KnotTheme.Fonts.bodyMedium)
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func fieldLabel(_ text: String, systemImage: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(KnotTheme.Fonts.captionMedium)
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text(verbatim: text)
                .font(KnotTheme.Fonts.callout)
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(KnotTheme.Fonts.microSemibold)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.72),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
        )
    }

    private func validationMessage(_ message: String) -> some View {
        Text(verbatim: message)
            .font(KnotTheme.Fonts.caption)
            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                .padding(.top, 1)
            Text(verbatim: message)
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(9)
        .background(
            KnotTheme.Colors.nimbleNegative.opacity(0.07),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
        )
    }

    private func kindOrder(_ kind: RefInfo.Kind) -> Int {
        switch kind {
        case .branch: return 0
        case .remoteBranch: return 1
        case .tag: return 2
        case .other: return 3
        }
    }

    private func refreshWorktreeListBeforeCreation() async {
        guard !isRefreshingWorktrees else { return }
        isRefreshingWorktrees = true
        await observedModel.refreshWorktrees(showError: true)
        guard !Task.isCancelled else { return }
        isRefreshingWorktrees = false
        hasRefreshedWorktrees = true
    }

    private func refreshOptions() {
        guard let model else {
            cachedAvailableBranches = []
            cachedStartPoints = []
            cachedStartPointsByID = [:]
            cachedLocalBranchNames = []
            cachedHeadAvailable = false
            return
        }
        let refs = model.snapshot.refs
        let occupied = Set(model.worktrees.compactMap(\.branchName))
        cachedAvailableBranches = refs
            .filter { ref in
                ref.kind == .branch
                    && !ref.isHead
                    && !occupied.contains(ref.shortName)
            }
            .sorted { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending }
        cachedLocalBranchNames = Set(
            refs.filter { $0.kind == .branch }.map(\.shortName)
        )
        cachedHeadAvailable = model.snapshot.status.branch.oid != nil
            || refs.contains(where: \.isHead)

        var options: [StartPointOption] = []
        if cachedHeadAvailable {
            options.append(StartPointOption(
                id: "HEAD",
                title: "HEAD",
                badge: L10n.t("当前"),
                value: "HEAD"
            ))
        }
        let sortedRefs = refs.sorted { lhs, rhs in
            if lhs.kind != rhs.kind {
                return kindOrder(lhs.kind) < kindOrder(rhs.kind)
            }
            return lhs.shortName.localizedStandardCompare(rhs.shortName) == .orderedAscending
        }
        for ref in sortedRefs {
            switch ref.kind {
            case .branch:
                options.append(StartPointOption(
                    id: "branch:\(ref.shortName)",
                    title: ref.shortName,
                    badge: ref.isHead ? L10n.t("当前") : L10n.t("本地"),
                    value: ref.shortName
                ))
            case .remoteBranch:
                if ref.shortName.hasSuffix("/HEAD") { continue }
                options.append(StartPointOption(
                    id: "remote:\(ref.fullName)",
                    title: ref.shortName,
                    badge: L10n.t("远端"),
                    value: ref.shortName
                ))
            case .tag:
                options.append(StartPointOption(
                    id: "tag:\(ref.fullName)",
                    title: ref.shortName,
                    badge: L10n.t("标签"),
                    value: ref.shortName
                ))
            case .other:
                continue
            }
        }
        cachedStartPoints = options
        cachedStartPointsByID = Dictionary(
            options.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        if !cachedAvailableBranches.contains(where: { $0.shortName == selectedBranch }) {
            selectedBranch = cachedAvailableBranches.first?.shortName ?? ""
        }
        if cachedStartPointsByID[startPointID] == nil {
            startPointID = cachedStartPoints.first?.id ?? ""
        }
    }

    private func initializeIfNeeded() {
        guard !didInitialize else { return }
        didInitialize = true
        if let preset = appModel.worktreeCreatePresetBranch,
           !preset.isEmpty,
           availableBranches.contains(where: { $0.shortName == preset }) {
            mode = .existing
            selectedBranch = preset
        } else {
            mode = .new
            selectedBranch = availableBranches.first?.shortName ?? ""
        }
        if headAvailable {
            startPointID = "HEAD"
        } else if let first = startPoints.first {
            startPointID = first.id
        }
        if targetPath.isEmpty {
            targetPath = suggestedTargetPath
        }
    }

    private func scheduleTargetPathCheck() {
        targetPathCheckTask?.cancel()
        let raw = trimmedTargetPath
        guard localTargetPathError == nil else {
            targetPathCheck = .idle
            targetPathCheckTask = nil
            return
        }
        targetPathCheck = .checking(path: raw)
        targetPathCheckTask = Task { @MainActor [raw] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let checkTask = Task.detached(priority: .utility) {
                Self.checkTargetPathFilesystem(raw)
            }
            let failure = await withTaskCancellationHandler {
                await checkTask.value
            } onCancel: {
                checkTask.cancel()
            }
            guard !Task.isCancelled else { return }
            if let failure {
                targetPathCheck = .invalid(path: raw, failure: failure)
            } else {
                targetPathCheck = .valid(path: raw)
            }
        }
    }

    nonisolated private static func checkTargetPathFilesystem(_ raw: String) -> TargetPathCheckFailure? {
        let standardized = URL(fileURLWithPath: raw).standardizedFileURL.path
        if FileManager.default.fileExists(atPath: standardized) {
            return .exists
        }
        let parent = URL(fileURLWithPath: standardized).deletingLastPathComponent().path
        if !FileManager.default.fileExists(atPath: parent) {
            return .missingParent
        }
        return nil
    }

    private func syncSuggestedPath() {
        if mode == .existing, selectedBranch.isEmpty {
            selectedBranch = availableBranches.first?.shortName ?? ""
        }
        guard !userEditedPath else { return }
        targetPath = suggestedTargetPath
    }

    private func chooseParentDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.t("选择")
        panel.message = L10n.t("选择用于存放新工作树的父目录")
        let initial = selectedParentPath.isEmpty ? defaultParentPath : selectedParentPath
        if !initial.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: initial, isDirectory: true)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selectedParentPath = url.path
        userEditedPath = false
        targetPath = suggestedTargetPath
    }

    private func createIfPossible() {
        guard canCreate, let branch = nonEmptyBranchForCreation() else { return }
        let path = targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let creatingNew = mode == .new
        let start = creatingNew ? selectedStartPoint?.value : nil
        isCreating = true
        appModel.clearWorktreeActionError()
        Task { @MainActor in
            let created = await appModel.createWorktree(
                path: path,
                branch: branch,
                createBranch: creatingNew,
                startPoint: start,
                openAfterCreate: openAfterCreate
            )
            isCreating = false
            if created != nil, !openAfterCreate {
                appModel.dismissWorktreeCreateSheet()
            }
        }
    }

    private func nonEmptyBranchForCreation() -> String? {
        switch mode {
        case .existing:
            return selectedBranch.isEmpty ? nil : selectedBranch
        case .new:
            let name = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : name
        }
    }
}
