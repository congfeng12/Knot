import DesignSystem
import GitKit
import SwiftUI

/// Merge code review: a small source/target confirmation sheet (modelled on
/// `MergeSheet`) that animates into a large read-only diff window when the
/// person confirms. The preview can switch between side-by-side and block
/// (unified) comparison and reorders hunks so new methods come first with
/// their related edits immediately after.
struct MergeReviewSheet: View {
    @ObservedObject var model: RepoViewModel
    let request: RepoViewModel.MergeReviewRequest

    @Environment(\.dismiss) private var dismiss
    @AppStorage("settings.ai.mergePreviewAssist") private var aiEnabled = false

    private var aiAssistActive: Bool {
        aiEnabled && aiAvailability.hasUsableKey
    }

    private enum Phase {
        case confirm
        case preview
    }

    private enum PreviewLayout: String {
        case sideBySide
        case unified
    }

    @State private var phase: Phase = .confirm
    @State private var sourceID: String
    @State private var targetID: String
    @State private var sourceQuery = ""
    @State private var targetQuery = ""

    @State private var previewSource: RefInfo?
    @State private var previewTarget: RefInfo?
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var reviewDiff: MergeReviewDiff?
    @State private var rawFiles: [FileDiff] = []
    @State private var organizedFiles: [FileDiff] = []
    @State private var selectedFileID: String?
    @State private var layout: PreviewLayout = .sideBySide
    @State private var organizeHunks = true
    @State private var loadToken = 0
    @State private var loadTask: Task<Void, Never>?
    @State private var organizeTask: Task<Void, Never>?
    @StateObject private var assistant = AIAssistController()
    @ObservedObject private var aiAvailability = AIAssistAvailability.shared
    @StateObject private var cache = BranchLookupCache()

    init(model: RepoViewModel, request: RepoViewModel.MergeReviewRequest) {
        self.model = model
        self.request = request
        _sourceID = State(initialValue: request.source.id)
        _targetID = State(initialValue: request.target.id)
    }

    // MARK: - Branch lookup

    private func ensureCache() {
        cache.prepare(
            snapshot: model.snapshot,
            repositoryPath: model.repositoryURL.path
        )
    }

    private var localBranches: [RefInfo] {
        ensureCache()
        return cache.localBranches
    }

    private var currentBranch: RefInfo? {
        localBranches.first(where: \.isHead)
    }

    private func branchOrder(_ lhs: RefInfo, _ rhs: RefInfo) -> Bool {
        if lhs.isHead != rhs.isHead { return lhs.isHead }
        return lhs.shortName.localizedStandardCompare(rhs.shortName) == .orderedAscending
    }

    private func branch(for id: String) -> RefInfo? {
        guard !id.isEmpty else { return nil }
        ensureCache()
        return cache.branch(forID: id)
    }

    private var source: RefInfo? {
        branch(for: sourceID) ?? currentBranch
    }

    private var target: RefInfo? {
        branch(for: targetID) ?? currentBranch
    }

    /// The preview is read-only, so compare the exact refs (not local-branch
    /// display names). This allows reviewing `origin/main` against `main` even
    /// though both map to the same local name.
    private var sameBranch: Bool {
        guard let source, let target else { return false }
        return source.id == target.id
    }

    private var canConfirm: Bool {
        source != nil && target != nil && !sameBranch
    }

    private struct BranchMatches {
        let items: [RefInfo]
        let total: Int
    }

    private func branches(for query: String, selectedID: String) -> BranchMatches {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [RefInfo]
        var total: Int
        if trimmed.isEmpty {
            result = localBranches
            total = result.count
        } else {
            ensureCache()
            let matches = cache.searchableRefs.filter {
                $0.shortName.localizedCaseInsensitiveContains(trimmed)
            }
            total = matches.count
            result = Array(matches.sorted(by: branchOrder).prefix(150))
        }
        if trimmed.isEmpty,
           let selected = branch(for: selectedID),
           selected.kind == .remoteBranch,
           !result.contains(where: { $0.id == selected.id }) {
            result.insert(selected, at: 0)
            total = max(total, result.count)
        }
        return BranchMatches(items: result, total: total)
    }

    // MARK: - Body

    var body: some View {
        Group {
            switch phase {
            case .confirm:
                confirmContent
                    .transition(.opacity)
            case .preview:
                previewContent
                    .transition(.opacity)
            }
        }
        .padding(phase == .confirm ? 20 : 16)
        .frame(
            width: phase == .confirm ? 700 : 1160,
            height: phase == .confirm ? 486 : 780,
            alignment: .topLeading
        )
        .background(KnotTheme.Colors.nimbleBackground)
        .animation(.spring(response: 0.46, dampingFraction: 0.86), value: phase)
        .onChange(of: organizeHunks) { _, enabled in
            if enabled {
                startOrganizing(token: loadToken)
            }
        }
        #if DEBUG
        .task {
            guard DebugFlags.isOn("KNOT_PREVIEW_MERGE_REVIEW_PREVIEW") else { return }
            try? await Task.sleep(nanoseconds: 150_000_000)
            confirm()
        }
        #endif
        .onDisappear {
            loadToken &+= 1
            loadTask?.cancel()
            loadTask = nil
            organizeTask?.cancel()
            organizeTask = nil
            assistant.reset()
        }
    }

    // MARK: - Confirm step

    private var confirmContent: some View {
        let sourceMatches = branches(for: sourceQuery, selectedID: sourceID)
        let targetMatches = branches(for: targetQuery, selectedID: targetID)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("合并代码评审"))
                        .font(.system(size: 16, weight: .semibold))
                    Text(L10n.t("选择合并来源与目标分支，确认后查看合并预览。预览不会执行合并或修改分支。"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                AIStatusBadge(isEnabled: aiAssistActive)
            }

            HStack(alignment: .top, spacing: 12) {
                MergeBranchPane(
                    title: L10n.t("合并来源"),
                    placeholder: L10n.t("搜索来源分支"),
                    branches: sourceMatches.items,
                    totalMatches: sourceMatches.total,
                    selectedID: sourceID,
                    query: $sourceQuery,
                    onSelect: {
                        sourceID = $0.id
                        assistant.reset()
                    }
                )

                VStack {
                    Spacer(minLength: 34)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    Spacer(minLength: 34)
                }
                .frame(width: 22)

                MergeBranchPane(
                    title: L10n.t("合并目标"),
                    placeholder: L10n.t("搜索目标分支"),
                    branches: targetMatches.items,
                    totalMatches: targetMatches.total,
                    selectedID: targetID,
                    query: $targetQuery,
                    onSelect: {
                        targetID = $0.id
                        assistant.reset()
                    }
                )
            }

            if sameBranch {
                Text(L10n.t("左右选择的是同一个分支，请更换一侧后再查看预览。"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: 12) {
                Text(L10n.t("仅生成代码对比预览"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                Button(L10n.t("取消")) {
                    close()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                .keyboardShortcut(.cancelAction)

                Button(L10n.t("确认并预览")) {
                    confirm()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(!canConfirm)
            }
        }
    }

    // MARK: - Preview step

    private var displayedFiles: [FileDiff] {
        organizeHunks ? (organizedFiles.isEmpty ? rawFiles : organizedFiles) : rawFiles
    }

    private var selectedFile: FileDiff? {
        let files = displayedFiles
        guard let selectedFileID else { return files.first }
        return files.first(where: { $0.id == selectedFileID }) ?? files.first
    }

    private var previewContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            previewHeader
                .padding(.bottom, 10)

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)

            Group {
                if isLoading {
                    loadingView
                } else if let loadError {
                    errorView(loadError)
                } else if reviewDiff != nil {
                    previewBody
                } else {
                    loadingView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if aiAssistActive {
                AIAssistSection(
                    isEnabled: aiAssistActive,
                    controller: assistant,
                    isReady: reviewDiff != nil && !isLoading,
                    actionTitle: L10n.t("生成 AI 评审"),
                    idleHint: L10n.t("由 AI 评审本次合并差异，指出潜在风险与测试建议。"),
                    onRun: runAIAssist
                )
                .padding(.horizontal, 14)
                .padding(.top, 8)
            }

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)
                .padding(.top, 8)

            previewFooter
                .padding(.top, 8)
        }
    }

    private var previewHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(KnotTheme.Colors.nimbleModified.opacity(0.12))
                    .frame(width: 32, height: 32)
                Image(systemName: "arrow.triangle.merge")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(L10n.t("合并代码评审"))
                        .font(.system(size: 15, weight: .semibold))
                    AIStatusBadge(isEnabled: aiAssistActive, compact: true)
                }

                HStack(spacing: 6) {
                    branchPill(previewSource?.shortName ?? "—")
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    branchPill(previewTarget?.shortName ?? "—")
                    if let diff = reviewDiff {
                        Text(verbatim: baseSummary(diff))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                        Text(verbatim: L10n.tFormat("%d 文件", diff.files.count))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Text(verbatim: "+\(diff.additions)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(KnotTheme.Colors.nimblePositive)
                        Text(verbatim: "-\(diff.removals)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    }
                }
            }

            Spacer(minLength: 8)

            Picker("", selection: $layout) {
                Text(L10n.t("左右对比")).tag(PreviewLayout.sideBySide)
                Text(L10n.t("代码块对比")).tag(PreviewLayout.unified)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 176)
            .help(L10n.t("切换左右并排与代码块修改对比"))

            Toggle(isOn: $organizeHunks) {
                Text(L10n.t("按关联整理"))
                    .font(.system(size: 11))
            }
            .toggleStyle(.checkbox)
            .help(L10n.t("新增方法/类型排在前面，相关修改紧随其后"))
        }
    }

    private func branchPill(_ name: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 8.5, weight: .semibold))
            Text(verbatim: name)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(KnotTheme.Colors.nimbleModified)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(KnotTheme.Colors.nimbleModified.opacity(0.09), in: Capsule())
    }

    private func baseSummary(_ diff: MergeReviewDiff) -> String {
        if let base = diff.mergeBase {
            return L10n.tFormat("基准 %@ · %d 提交", String(base.prefix(7)), diff.commitCount)
        }
        return L10n.tFormat("无共同祖先 · %d 提交", diff.commitCount)
    }

    private var loadingView: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailLoadingCard(
                title: L10n.t("正在计算合并差异…"),
                detail: L10n.t("正在比较来源分支与合并基准")
            )
            Spacer(minLength: 0)
        }
        .padding(16)
        .transition(.opacity)
    }

    private func errorView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                Text(L10n.t("无法生成合并预览"))
                    .font(.system(size: 12.5, weight: .semibold))
            }
            Text(verbatim: message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Button(L10n.t("Retry")) {
                    if let source = previewSource, let target = previewTarget {
                        loadReview(source: source, target: target)
                    }
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var previewBody: some View {
        let files = displayedFiles
        let selected = selectedFile
        return HStack(spacing: 0) {
            fileSidebar(files, currentSelectionID: selected?.id)
                .frame(width: 278)

            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(width: 1)

            diffPane(selected)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .transition(.opacity)
    }

    private func fileSidebar(_ files: [FileDiff], currentSelectionID: String?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(L10n.t("变更文件"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                Text(verbatim: "\(files.count)")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5)
                    .frame(height: 15)
                    .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
                Spacer(minLength: 0)
                if organizeHunks {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .help(L10n.t("已按关联整理：新增方法优先，相关修改紧随其后"))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)

            if files.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 20))
                        .foregroundStyle(.tertiary)
                    Text(L10n.t("两个分支没有差异"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 1) {
                        ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
                            MergeReviewFileRow(
                                file: file,
                                index: index,
                                isSelected: file.id == currentSelectionID
                            )
                            .onTapGesture {
                                selectedFileID = file.id
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                }
            }
        }
        .background(KnotTheme.Colors.nimbleCardBackground.opacity(0.55))
    }

    @ViewBuilder
    private func diffPane(_ selected: FileDiff?) -> some View {
        if let file = selected {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    FileTypeIcon(path: displayPath(file), size: 14)
                    Text(verbatim: file.displayPath)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(file.displayPath)
                    changeBadge(file)
                    Spacer(minLength: 8)
                    Text(verbatim: "+\(file.additions)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(KnotTheme.Colors.nimblePositive)
                    Text(verbatim: "-\(file.removals)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(KnotTheme.Colors.nimbleCardBackground)

                Rectangle()
                    .fill(KnotTheme.Colors.nimbleDivider)
                    .frame(height: 1)

                let diff = reviewDiff
                let revision = "\(diff?.sourceOID ?? "")-\(diff?.targetOID ?? "")-\(diff?.mergeBase ?? "")"
                let ordering = organizeHunks
                    ? (organizedFiles.isEmpty ? "organizing" : "organized")
                    : "raw"
                FileDiffView(
                    model: model,
                    file: file,
                    showsHunkActions: false,
                    layoutOverride: layout == .sideBySide ? .sideBySide : .unified,
                    presentationKey: "merge-review-\(request.id.uuidString)-\(revision)-\(file.id)-\(ordering)"
                )
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 24))
                    .foregroundStyle(.tertiary)
                Text(L10n.t("选择左侧文件查看合并差异"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func displayPath(_ file: FileDiff) -> String {
        file.newPath.isEmpty ? file.oldPath : file.newPath
    }

    @ViewBuilder
    private func changeBadge(_ file: FileDiff) -> some View {
        if let text = changeLabel(file) {
            Text(verbatim: text)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(changeColor(file))
                .padding(.horizontal, 4)
                .frame(height: 14)
                .background(changeColor(file).opacity(0.11), in: Capsule())
        }
    }

    private func changeLabel(_ file: FileDiff) -> String? {
        if file.isNewFile { return L10n.t("新增") }
        if file.isDeletedFile { return L10n.t("删除") }
        if file.oldPath != file.newPath { return L10n.t("重命名") }
        return nil
    }

    private func changeColor(_ file: FileDiff) -> Color {
        if file.isNewFile { return KnotTheme.Colors.nimblePositive }
        if file.isDeletedFile { return KnotTheme.Colors.nimbleNegative }
        return KnotTheme.Colors.nimbleGroupOrange
    }

    private var previewFooter: some View {
        HStack(spacing: 10) {
            if organizeHunks, reviewDiff != nil, !isLoading, !organizedFiles.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9, weight: .semibold))
                    Text(L10n.t("已按关联整理：新增方法优先，相关修改紧随其后"))
                        .font(.system(size: 10))
                }
                .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            Button(L10n.t("重新选择")) {
                resetToConfirm()
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .disabled(isLoading)
            Button(L10n.t("Close")) {
                close()
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)
        }
    }

    // MARK: - Actions

    private func confirm() {
        guard canConfirm, let source, let target else { return }
        previewSource = source
        previewTarget = target
        withAnimation(.spring(response: 0.46, dampingFraction: 0.86)) {
            phase = .preview
        }
        loadReview(source: source, target: target)
    }

    private func resetToConfirm() {
        loadToken &+= 1
        loadTask?.cancel()
        loadTask = nil
        organizeTask?.cancel()
        organizeTask = nil
        assistant.reset()
        isLoading = false
        loadError = nil
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
            phase = .confirm
        }
    }

    private func close() {
        loadToken &+= 1
        loadTask?.cancel()
        loadTask = nil
        organizeTask?.cancel()
        organizeTask = nil
        assistant.reset()
        model.dismissMergeReview()
        dismiss()
    }

    private func loadReview(source: RefInfo, target: RefInfo) {
        loadToken &+= 1
        let token = loadToken
        loadTask?.cancel()
        organizeTask?.cancel()
        organizeTask = nil
        isLoading = true
        loadError = nil
        reviewDiff = nil
        rawFiles = []
        organizedFiles = []
        selectedFileID = nil
        assistant.reset()

        let repository = model.session.repository
        let sourceRef = source.fullName
        let targetRef = target.fullName
        loadTask = Task {
            do {
                let diff = try await repository.mergeReviewDiff(
                    source: sourceRef,
                    target: targetRef
                )
                try Task.checkCancellation()
                guard token == loadToken, !Task.isCancelled else { return }
                reviewDiff = diff
                rawFiles = diff.files
                organizedFiles = []
                selectedFileID = diff.files.first?.id
                isLoading = false
                // Show the raw diff immediately; organize hunks in the
                // background when the relevance ordering toggle is on.
                startOrganizing(token: token)
            } catch is CancellationError {
                return
            } catch {
                guard token == loadToken, !Task.isCancelled else { return }
                let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                loadError = SecretRedactor.redact(text)
                isLoading = false
            }
        }
    }

    private func startOrganizing(token: Int) {
        guard organizeHunks, organizedFiles.isEmpty, !rawFiles.isEmpty else { return }
        organizeTask?.cancel()
        let files = rawFiles
        organizeTask = Task {
            let organized = await Task.detached(priority: .userInitiated) {
                MergeReviewOrganizer.organize(files)
            }.value
            guard token == loadToken, !Task.isCancelled else { return }
            organizedFiles = organized
            if let current = selectedFileID, organized.contains(where: { $0.id == current }) == false {
                selectedFileID = organized.first?.id
            } else if selectedFileID == nil {
                selectedFileID = organized.first?.id
            }
        }
    }

    private func runAIAssist() {
        guard let diff = reviewDiff, let source = previewSource, let target = previewTarget else {
            return
        }
        let promptDiff = MergeReviewDiff(
            mergeBase: diff.mergeBase,
            sourceOID: diff.sourceOID,
            targetOID: diff.targetOID,
            files: displayedFiles,
            commitCount: diff.commitCount,
            hasMergeBase: diff.hasMergeBase
        )
        let sourceName = source.shortName
        let targetName = target.shortName
        let organized = organizeHunks
        assistant.run {
            AIPromptBuilder.mergePreviewPrompt(
                sourceName: sourceName,
                targetName: targetName,
                diff: promptDiff,
                organized: organized
            )
        }
    }
}

// MARK: - File row

private struct MergeReviewFileRow: View {
    let file: FileDiff
    let index: Int
    let isSelected: Bool
    @State private var isHovered = false

    private var path: String {
        file.newPath.isEmpty ? file.oldPath : file.newPath
    }

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Text(verbatim: "\(index + 1)")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 18, alignment: .trailing)
                .padding(.top, 2)

            FileTypeIcon(path: path, size: 13)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: path)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
                HStack(spacing: 5) {
                    if file.isNewFile {
                        Text(L10n.t("新增"))
                            .foregroundStyle(KnotTheme.Colors.nimblePositive)
                    } else if file.isDeletedFile {
                        Text(L10n.t("删除"))
                            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    } else if file.oldPath != file.newPath {
                        Text(L10n.t("重命名"))
                            .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
                    }
                    Text(verbatim: "+\(file.additions)")
                        .foregroundStyle(KnotTheme.Colors.nimblePositive)
                    Text(verbatim: "-\(file.removals)")
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                    if !file.hunks.isEmpty {
                        Text(verbatim: L10n.tFormat("%d 块", file.hunks.count))
                            .foregroundStyle(.tertiary)
                    }
                }
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(
                    isSelected
                        ? KnotTheme.Colors.nimbleSelection
                        : (isHovered ? KnotTheme.Colors.nimbleHoverFill : Color.clear)
                )
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}
