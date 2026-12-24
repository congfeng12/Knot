import AppKit
import DesignSystem
import GitKit
import PlatformKit
import SwiftUI

/// Merge code review: a small source/target confirmation sheet (modelled on
/// `MergeSheet`) that animates into a large read-only diff window when the
/// person confirms. The preview can switch between side-by-side and block
/// (unified) comparison and reorders hunks so new methods come first with
/// their related edits immediately after.
struct MergeReviewSheet: View {
    @ObservedObject var model: RepoViewModel
    let request: RepoViewModel.MergeReviewRequest
    let onPreviewStateChange: ((Bool) -> Void)?

    @AppStorage("settings.ai.mergePreviewAssist") private var aiEnabled = false

    private var aiAssistActive: Bool {
        aiEnabled && aiAvailability.hasUsableKey
    }

    private enum Phase: Equatable {
        case confirm
        case preview
    }

    private enum PreviewLayout: String, Hashable {
        case sideBySide
        case unified
    }

    private enum PreviewMode: Hashable {
        case modules
        case references
        case diff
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
    @State private var sortedRawFiles: [FileDiff] = []
    @State private var organizedFiles: [FileDiff] = []
    @State private var selectedFileID: String?
    /// The merge review opens in the unified block-diff layout by default.
    @State private var layout: PreviewLayout = .unified
    @State private var organizeHunks = true
    /// Local Git analysis drives the default reference tree; AI assistance is
    /// only an optional action inside the preview.
    @State private var previewMode: PreviewMode = .modules
    @State private var referenceDetail: MergeReferenceDetailRequest?
    @State private var reviewedFilePaths: Set<String> = []
    @State private var reviewScopeKey = ""
    @State private var pendingDiffScrollFileID: String?
    @State private var horizontalPanOffset: CGFloat = 0

    @State private var referenceAnalysis: MergeReferenceAnalysis?
    @State private var referenceAnalysisError: String?
    @State private var referenceAnalysisLoading = false
    @State private var referenceAnalysisTask: Task<Void, Never>?
    @State private var referenceAnalysisToken = 0
    @AppStorage(ReferenceAnalysisSettings.concurrencyKey)
    private var referenceAnalysisConcurrency = ReferenceAnalysisSettings.defaultConcurrency
    @State private var presentations: [String: DiffPresentation] = [:]
    @State private var flatRows: [MergeReviewFlatRow] = []
    @State private var renderGeneration = 0
    @State private var renderTask: Task<Void, Never>?
    @State private var isRenderingDiff = false
    @State private var isOrganizing = false
    @State private var scrollRequestID = UUID()
    @State private var scrollRequestFileID: String?
    @State private var loadToken = 0
    @State private var loadTask: Task<Void, Never>?
    @State private var organizeTask: Task<Void, Never>?
    @StateObject private var assistant = AIAssistController()
    @ObservedObject private var aiAvailability = AIAssistAvailability.shared
    @StateObject private var cache = BranchLookupCache()

    init(
        model: RepoViewModel,
        request: RepoViewModel.MergeReviewRequest,
        onPreviewStateChange: ((Bool) -> Void)? = nil
    ) {
        self.model = model
        self.request = request
        self.onPreviewStateChange = onPreviewStateChange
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
        contentAfterObservers
    }

    private var phaseContent: some View {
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
        // 独立窗口的尺寸与最小尺寸由 MergeReviewWindowPresenter 控制；
        // 这里只填满窗口，避免 SwiftUI ideal size 反向驱动窗口缩放。
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(KnotTheme.Colors.nimbleBackground)
        .background(referenceDetailWindowPresenter)
    }

    /// 节点修改详情使用独立可拖动、可缩放的窗口展示，避免遮挡评审内容。
    private var referenceDetailWindowPresenter: some View {
        let detail = phase == .preview ? referenceDetail : nil
        let detailFile = detail.flatMap { request in
            displayedFiles.first { displayPath($0) == request.filePath }
        }
        let filePath = detail?.filePath
        return MergeReferenceDetailWindowPresenter(
            request: detail,
            file: detailFile,
            onOpenDiff: detailFile == nil || filePath == nil
                ? nil
                : {
                    if let filePath {
                        openReferenceFileDiffFromDetail(filePath)
                    }
                },
            onClose: closeReferenceDetail
        )
    }

    private var contentWithLifecycle: some View {
        phaseContent
            .onAppear {
                reconcileSelections()
                onPreviewStateChange?(phase == .preview)
            }
            .onChange(of: phase) { _, newPhase in
                onPreviewStateChange?(newPhase == .preview)
            }
    }

    private var contentWithConfigurationObservers: some View {
        contentWithLifecycle
            .onChange(of: organizeHunks) { _, enabled in
                organizeTask?.cancel()
                organizeTask = nil
                if enabled {
                    startOrganizing(token: loadToken)
                } else {
                    isOrganizing = false
                }
                refreshFlatContent()
            }
            .onChange(of: layout) { _, _ in
                horizontalPanOffset = 0
                guard !presentations.isEmpty else { return }
                refreshFlatRows(using: presentations)
            }
    }

    private var contentWithPreviewObservers: some View {
        contentWithConfigurationObservers
            .onChange(of: previewMode) { _, mode in
                switch mode {
                case .modules, .references:
                    if mode == .modules {
                        referenceDetail = nil
                    }
                    startReferenceAnalysisIfNeeded()
                case .diff:
                    referenceDetail = nil
                    if referenceAnalysisLoading {
                        // Switching to the code diff should stop expensive
                        // static reference scans rather than keep them running hidden.
                        referenceAnalysisToken &+= 1
                        referenceAnalysisTask?.cancel()
                        referenceAnalysisTask = nil
                        referenceAnalysisLoading = false
                    }
                }
            }
            .onChange(of: model.repositoryURL) { _, _ in
                // A sheet left open while another project tab becomes active must
                // never carry over that project's refs or cached diff state.
                closeForRepositoryChange()
            }
    }

    #if DEBUG
    private var contentWithDebugTask: some View {
        contentWithPreviewObservers
            .task {
                guard DebugFlags.isOn("KNOT_PREVIEW_MERGE_REVIEW_PREVIEW") else { return }
                try? await Task.sleep(nanoseconds: 150_000_000)
                confirm()
            }
    }

    private var contentAfterObservers: some View {
        contentWithDebugTask
            .onDisappear {
                resetOnDisappear()
            }
    }
    #else
    private var contentAfterObservers: some View {
        contentWithPreviewObservers
            .onDisappear {
                resetOnDisappear()
            }
    }
    #endif

    private func resetOnDisappear() {
        loadToken &+= 1
        loadTask?.cancel()
        loadTask = nil
        organizeTask?.cancel()
        organizeTask = nil
        renderTask?.cancel()
        renderTask = nil
        resetReferenceAnalysis()
        assistant.reset()
    }

    // MARK: - Confirm step

    private var confirmContent: some View {
        let sourceMatches = branches(for: sourceQuery, selectedID: sourceID)
        let targetMatches = branches(for: targetQuery, selectedID: targetID)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("合并代码评审"))
                        .font(KnotTheme.Fonts.largeTitle)
                    Text(L10n.t("选择合并来源与目标分支，确认后查看合并预览。预览不会执行合并或修改分支。"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .overlay(MergeReviewWindowDragArea())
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
                        .font(KnotTheme.Fonts.sheetTitleMedium)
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
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: 12) {
                Text(L10n.t("仅生成代码对比预览"))
                    .font(KnotTheme.Fonts.small)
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
        if organizeHunks, !organizedFiles.isEmpty {
            return organizedFiles
        }
        return sortedRawFiles
    }

    private var showsReferenceTree: Bool {
        previewMode == .references
    }

    private var showsModuleWorkspace: Bool {
        previewMode == .modules
    }

    private var selectedDisplayPath: String? {
        guard let selectedFileID,
              let file = displayedFiles.first(where: { $0.id == selectedFileID }) else {
            return nil
        }
        return displayPath(file)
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
                    .font(KnotTheme.Fonts.title)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(L10n.t("合并代码评审"))
                        .font(KnotTheme.Fonts.sheetTitle)
                    AIStatusBadge(isEnabled: aiAssistActive, compact: true)
                }

                HStack(spacing: 6) {
                    branchPill(previewSource?.shortName ?? "—")
                    Image(systemName: "arrow.right")
                        .font(KnotTheme.Fonts.captionSemibold)
                        .foregroundStyle(.tertiary)
                    branchPill(previewTarget?.shortName ?? "—")
                    if let diff = reviewDiff {
                        Text(verbatim: baseSummary(diff))
                            .font(KnotTheme.Fonts.footnoteMono)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                        Text(verbatim: L10n.tFormat("%d 文件", diff.files.count))
                            .font(KnotTheme.Fonts.footnote)
                            .foregroundStyle(.secondary)
                        Text(verbatim: "+\(diff.additions)")
                            .font(KnotTheme.Fonts.footnoteSemiboldMono)
                            .foregroundStyle(KnotTheme.Colors.nimblePositive)
                        Text(verbatim: "-\(diff.removals)")
                            .font(KnotTheme.Fonts.footnoteSemiboldMono)
                            .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        if !diff.files.isEmpty {
                            Text(verbatim: L10n.tFormat(
                                "已看 %d / %d",
                                reviewedFilePaths.count,
                                diff.files.count
                            ))
                            .font(KnotTheme.Fonts.footnoteSemiboldMono)
                            .foregroundStyle(
                                reviewedFilePaths.count == diff.files.count
                                    ? KnotTheme.Colors.nimblePositive
                                    : .secondary
                            )
                            .padding(.horizontal, 6)
                            .frame(height: 18)
                            .background(
                                (reviewedFilePaths.count == diff.files.count
                                    ? KnotTheme.Colors.nimblePositive
                                    : KnotTheme.Colors.nimbleControlFill
                                ).opacity(0.12),
                                in: Capsule()
                            )
                        }
                    }
                }
            }
            .overlay(MergeReviewWindowDragArea())

            Spacer(minLength: 8)

            KnotSegmentedControl(
                options: [
                    KnotSegmentedOption(
                        value: PreviewMode.modules,
                        title: L10n.t("模块评审"),
                        systemImage: "square.stack.3d.up",
                        help: L10n.t("模块评审工作台")
                    ),
                    KnotSegmentedOption(
                        value: PreviewMode.references,
                        title: L10n.t("引用树"),
                        systemImage: "arrow.triangle.branch",
                        help: L10n.t("引用树")
                    ),
                    KnotSegmentedOption(
                        value: PreviewMode.diff,
                        title: L10n.t("代码差异"),
                        systemImage: "chevron.left.forwardslash.chevron.right",
                        help: L10n.t("代码差异")
                    )
                ],
                selection: $previewMode,
                fontSize: 10.5,
                horizontalPadding: 8
            )
            .help(L10n.t("查看模块评审工作台、修改方法与引用层级，或查看代码差异"))

            if previewMode == .diff {
                if isOrganizing || isRenderingDiff {
                    ProgressView()
                        .controlSize(.mini)
                        .help(L10n.t(isOrganizing ? "正在按关联整理…" : "正在刷新差异…"))
                }

                KnotSegmentedControl(
                    options: [
                        KnotSegmentedOption(
                            value: PreviewLayout.sideBySide,
                            title: L10n.t("左右对比"),
                            systemImage: "rectangle.split.2x1",
                            help: L10n.t("左右对比")
                        ),
                        KnotSegmentedOption(
                            value: PreviewLayout.unified,
                            title: L10n.t("代码块对比"),
                            systemImage: "rectangle",
                            help: L10n.t("代码块对比")
                        )
                    ],
                    selection: $layout,
                    fontSize: 10.5,
                    horizontalPadding: 8
                )
                .help(L10n.t("切换左右并排与代码块修改对比"))

                Toggle(isOn: $organizeHunks) {
                    Text(L10n.t("按关联整理"))
                        .font(KnotTheme.Fonts.body)
                }
                .toggleStyle(.checkbox)
                .help(L10n.t("开启后按关联整理：每个新增方法紧跟相关修改；关闭后按修改类型和文件名排序"))
            } else if referenceAnalysisLoading {
                ProgressView()
                    .controlSize(.mini)
                    .help(L10n.t("正在分析修改方法与引用关系…"))
            }
        }
    }

    private func branchPill(_ name: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 8.5, weight: .semibold))
            Text(verbatim: name)
                .font(KnotTheme.Fonts.smallMediumMono)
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
        KnotErrorCard(
            title: L10n.t("无法生成合并预览"),
            message: message,
            retryTitle: L10n.t("Retry")
        ) {
            if let source = previewSource, let target = previewTarget {
                loadReview(source: source, target: target)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Flat all-files diff

    private var previewBody: some View {
        let files = displayedFiles
        return ScrollViewReader { proxy in
            Group {
                if showsModuleWorkspace {
                    moduleWorkspacePane
                } else {
                    HStack(spacing: 0) {
                        fileSidebar(files, currentSelectionID: selectedFileID) { file in
                            selectedFileID = file.id
                            KnotMotion.withMotion(KnotMotion.panel) {
                                proxy.scrollTo("file:\(file.id)", anchor: .topLeading)
                            }
                        }
                        .frame(width: 278)
                        .fixedSize(horizontal: true, vertical: false)

                        Rectangle()
                            .fill(KnotTheme.Colors.nimbleDivider)
                            .frame(width: 1)

                        if files.isEmpty {
                            VStack(spacing: 6) {
                                Image(systemName: "checkmark.circle")
                                    .font(.system(size: 24))
                                    .foregroundStyle(.tertiary)
                                Text(L10n.t("两个分支没有差异"))
                                    .font(KnotTheme.Fonts.bodyLarge)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if showsReferenceTree {
                            referenceTreePane
                        } else if flatRows.isEmpty {
                            VStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(L10n.t(isOrganizing ? "正在按关联整理差异…" : "正在准备代码差异…"))
                                    .font(KnotTheme.Fonts.body)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            GeometryReader { geometry in
                                let viewportWidth = max(geometry.size.width, 1)
                                let contentWidth = diffContentWidth(files: files, viewportWidth: viewportWidth)
                                let columnWidth = sideColumnWidth(viewportWidth: viewportWidth)
                                let maxPan = sideMaxHorizontalOffset(files: files, columnWidth: columnWidth)
                                let showsHorizontalBar = layout == .sideBySide && maxPan > 0.5
                                let barHeight: CGFloat = showsHorizontalBar ? HorizontalDiffScrollBar.height : 0
                                let appliedPan = layout == .sideBySide
                                    ? min(max(horizontalPanOffset, 0), maxPan)
                                    : 0
                                VStack(spacing: 0) {
                                    ScrollView([.vertical, .horizontal]) {
                                        LazyVStack(alignment: .leading, spacing: 0) {
                                            ForEach(flatRows) { row in
                                                flatRowView(
                                                    row,
                                                    contentWidth: contentWidth,
                                                    columnWidth: columnWidth,
                                                    horizontalOffset: appliedPan
                                                )
                                                .id(row.id)
                                            }
                                        }
                                        .frame(width: contentWidth, alignment: .leading)
                                        .frame(
                                            minHeight: max(geometry.size.height - barHeight, 0),
                                            alignment: .topLeading
                                        )
                                    }
                                    .background(KnotTheme.Colors.nimbleBackground)
                                    .background(
                                        HorizontalDiffScrollMonitor(
                                            maxOffset: layout == .sideBySide ? maxPan : 0,
                                            panOffset: $horizontalPanOffset
                                        )
                                    )
                                    .onAppear {
                                        consumePendingDiffScroll(proxy: proxy)
                                    }
                                    if showsHorizontalBar {
                                        HorizontalDiffScrollBar(
                                            maxOffset: maxPan,
                                            columnWidth: columnWidth,
                                            panOffset: $horizontalPanOffset
                                        )
                                        .frame(height: barHeight)
                                    }
                                }
                                .onChange(of: maxPan) { _, newValue in
                                    if horizontalPanOffset > newValue {
                                        horizontalPanOffset = newValue
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .onChange(of: scrollRequestID) { _, _ in
                guard let fileID = scrollRequestFileID else { return }
                KnotMotion.withMotion(KnotMotion.panel) {
                    proxy.scrollTo("file:\(fileID)", anchor: .topLeading)
                }
            }
            .onChange(of: flatRows.count) { _, _ in
                consumePendingDiffScroll(proxy: proxy)
            }
        }
        .transition(.opacity)
    }

    @ViewBuilder
    private var moduleWorkspacePane: some View {
        Group {
            if referenceAnalysisLoading {
                VStack(alignment: .leading, spacing: 10) {
                    DetailLoadingCard(
                        title: L10n.t("正在分析修改方法与引用关系…"),
                        detail: L10n.t("扫描全部修改方法并构建模块评审工作台")
                    )
                    Spacer(minLength: 0)
                }
                .padding(16)
                .transition(.opacity)
            } else if let error = referenceAnalysisError {
                referenceAnalysisErrorView(error)
            } else if let analysis = referenceAnalysis {
                MergeReviewModuleWorkspaceView(
                    workspace: MergeReviewModuleBuilder.build(
                        files: displayedFiles,
                        analysis: analysis
                    ),
                    highlightedFilePath: selectedDisplayPath,
                    onOpenFileDiff: { filePath in
                        openReferenceFileDiff(filePath)
                    },
                    reviewedFilePaths: reviewedFilePaths,
                    onToggleReviewed: { path in
                        toggleReviewed(path)
                    }
                )
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    DetailLoadingCard(
                        title: L10n.t("正在分析修改方法与引用关系…"),
                        detail: L10n.t("扫描全部修改方法并构建模块评审工作台")
                    )
                    Spacer(minLength: 0)
                }
                .padding(16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            startReferenceAnalysisIfNeeded()
        }
    }

    @ViewBuilder
    private var referenceTreePane: some View {
        Group {
            if referenceAnalysisLoading {
                VStack(alignment: .leading, spacing: 10) {
                    DetailLoadingCard(
                        title: L10n.t("正在分析修改方法与引用关系…"),
                        detail: L10n.t("扫描全部修改方法并构建跨文件引用层级")
                    )
                    Spacer(minLength: 0)
                }
                .padding(16)
                .transition(.opacity)
            } else if let error = referenceAnalysisError {
                referenceAnalysisErrorView(error)
            } else if let analysis = referenceAnalysis {
                MergeReferenceAnalysisView(
                    analysis: analysis,
                    highlightedFilePath: selectedDisplayPath,
                    fileDiffs: displayedFiles,
                    reviewedFilePaths: reviewedFilePaths,
                    onSelectFile: { filePath in
                        if let file = displayedFiles.first(where: { displayPath($0) == filePath }) {
                            selectedFileID = file.id
                        }
                    },
                    onShowDetail: { request in
                        KnotMotion.withMotion(KnotMotion.overlay) {
                            referenceDetail = request
                        }
                    }
                )
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    DetailLoadingCard(
                        title: L10n.t("正在分析修改方法与引用关系…"),
                        detail: L10n.t("扫描全部修改方法并构建跨文件引用层级")
                    )
                    Spacer(minLength: 0)
                }
                .padding(16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            startReferenceAnalysisIfNeeded()
        }
    }

    /// Jump from a modification detail popup to the full code-diff tab with
    /// the matching file selected.
    private func openReferenceFileDiff(_ filePath: String) {
        if let file = displayedFiles.first(where: { displayPath($0) == filePath }) {
            selectedFileID = file.id
            pendingDiffScrollFileID = file.id
        }
        KnotMotion.withMotion(KnotMotion.quick) {
            previewMode = .diff
        }
    }

    private func closeReferenceDetail() {
        guard referenceDetail != nil else { return }
        KnotMotion.withMotion(KnotMotion.quick) {
            referenceDetail = nil
        }
    }

    private func openReferenceFileDiffFromDetail(_ filePath: String) {
        KnotMotion.withMotion(KnotMotion.quick) {
            referenceDetail = nil
        }
        openReferenceFileDiff(filePath)
    }

    /// Consume the topology-jump scroll request only after the diff scroll
    /// view and its lazy rows have mounted.
    private func consumePendingDiffScroll(proxy: ScrollViewProxy) {
        guard let fileID = pendingDiffScrollFileID, !flatRows.isEmpty else { return }
        pendingDiffScrollFileID = nil
        DispatchQueue.main.async {
            KnotMotion.withMotion(KnotMotion.panel) {
                proxy.scrollTo("file:\(fileID)", anchor: .topLeading)
            }
        }
    }

    private func referenceAnalysisErrorView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(KnotTheme.Fonts.callout)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                Text(L10n.t("无法分析修改方法与引用关系"))
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
            }
            Text(verbatim: message)
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Button(L10n.t("Retry")) {
                    startReferenceAnalysisIfNeeded(force: true)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func startReferenceAnalysisIfNeeded(force: Bool = false) {
        guard phase == .preview, let diff = reviewDiff, !diff.files.isEmpty else { return }
        if !force, referenceAnalysisLoading || referenceAnalysis != nil {
            return
        }
        referenceAnalysisToken &+= 1
        let token = referenceAnalysisToken
        referenceAnalysisTask?.cancel()
        referenceAnalysisTask = nil
        referenceAnalysis = nil
        referenceAnalysisError = nil
        referenceAnalysisLoading = true
        let repository = model.session.repository
        referenceAnalysisTask = Task {
            do {
                let analysis = try await repository.mergeReferenceAnalysis(
                    for: diff,
                    maxConcurrency: ReferenceAnalysisSettings.normalized(referenceAnalysisConcurrency)
                )
                try Task.checkCancellation()
                guard token == referenceAnalysisToken else { return }
                referenceAnalysis = analysis
                referenceAnalysisLoading = false
                referenceAnalysisTask = nil
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                guard token == referenceAnalysisToken else { return }
                let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                referenceAnalysisError = SecretRedactor.redact(text)
                referenceAnalysisLoading = false
                referenceAnalysisTask = nil
            }
        }
    }

    private func resetReferenceAnalysis() {
        referenceAnalysisToken &+= 1
        referenceAnalysisTask?.cancel()
        referenceAnalysisTask = nil
        referenceAnalysisLoading = false
        referenceAnalysis = nil
        referenceAnalysisError = nil
        referenceDetail = nil
    }

    private func fileSidebar(
        _ files: [FileDiff],
        currentSelectionID: String?,
        onSelect: @escaping (FileDiff) -> Void
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(L10n.t("变更文件"))
                    .font(KnotTheme.Fonts.bodySemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                Text(verbatim: "\(files.count)")
                    .font(KnotTheme.Fonts.captionMediumMono)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5)
                    .frame(height: 15)
                    .background(KnotTheme.Colors.nimbleControlFill, in: Capsule())
                if !files.isEmpty {
                    Text(verbatim: L10n.tFormat(
                        "已看 %d / %d",
                        files.filter { reviewedFilePaths.contains(displayPath($0)) }.count,
                        files.count
                    ))
                    .font(KnotTheme.Fonts.captionMediumMono)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
                if isOrganizing {
                    ProgressView()
                        .controlSize(.mini)
                        .help(L10n.t("正在按关联整理…"))
                } else if organizeHunks {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(KnotTheme.Fonts.microSemibold)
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
                        .font(KnotTheme.Fonts.bodyLarge)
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
                                isSelected: file.id == currentSelectionID,
                                isReviewed: reviewedFilePaths.contains(displayPath(file)),
                                onToggleReviewed: {
                                    toggleReviewed(displayPath(file))
                                }
                            )
                            .onTapGesture {
                                onSelect(file)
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

    private func diffContentWidth(files: [FileDiff], viewportWidth: CGFloat) -> CGFloat {
        let viewport = max(viewportWidth, 1)
        switch layout {
        case .unified:
            let maximum = files.compactMap { presentations[$0.id]?.unifiedWidth }.max() ?? 0
            return max(viewport, maximum.rounded(.up))
        case .sideBySide:
            // 左右对比默认始终铺满当前窗口宽度，两列各占一半，
            // 避免某一文件的超长行把所有列撑大，将右侧内容挤到窗口外。
            return viewport
        }
    }

    private func sideColumnWidth(viewportWidth: CGFloat) -> CGFloat {
        let viewport = max(viewportWidth, 1)
        return max((viewport - 1) / 2, 150)
    }

    /// Horizontal pan range for side-by-side code text. Both columns share the
    /// same offset so their long lines stay aligned while panning left/right.
    private func sideMaxHorizontalOffset(files: [FileDiff], columnWidth: CGFloat) -> CGFloat {
        let widest = files.compactMap { file -> CGFloat? in
            guard let presentation = presentations[file.id] else { return nil }
            return max(presentation.sideWidths.old, presentation.sideWidths.new)
        }.max() ?? 0
        return max(0, widest.rounded(.up) - columnWidth)
    }

    nonisolated private static func makeFlatRows(
        files: [FileDiff],
        presentations: [String: DiffPresentation],
        layout: PreviewLayout
    ) -> [MergeReviewFlatRow] {
        if Task.isCancelled { return [] }
        var rows: [MergeReviewFlatRow] = []
        rows.reserveCapacity(
            files.reduce(0) { total, file in
                total + file.hunks.reduce(0) { $0 + $1.lines.count + 2 } + 3
            }
        )
        for (fileIndex, file) in files.enumerated() {
            if Task.isCancelled { return [] }
            let language = SyntaxLanguage(
                pathExtension: ((file.newPath.isEmpty ? file.oldPath : file.newPath) as NSString).pathExtension
            )
            rows.append(
                MergeReviewFlatRow(
                    id: "file:\(file.id)",
                    fileID: file.id,
                    language: language,
                    kind: .fileHeader(file, fileIndex)
                )
            )
            if file.isTruncated {
                rows.append(
                    MergeReviewFlatRow(
                        id: "truncated:\(file.id)",
                        fileID: file.id,
                        language: language,
                        kind: .truncated
                    )
                )
            }
            if file.kind == .binary {
                rows.append(
                    MergeReviewFlatRow(
                        id: "binary:\(file.id)",
                        fileID: file.id,
                        language: language,
                        kind: .notice(
                            title: L10n.t("二进制文件"),
                            systemImage: "doc.zipper",
                            description: file.notice ?? L10n.t("该文件没有可显示的文本差异。")
                        )
                    )
                )
                continue
            }
            if file.hunks.isEmpty {
                rows.append(
                    MergeReviewFlatRow(
                        id: "empty:\(file.id)",
                        fileID: file.id,
                        language: language,
                        kind: .notice(
                            title: L10n.t("没有差异"),
                            systemImage: "equal.circle",
                            description: file.notice ?? L10n.t("文件与仓库版本一致。")
                        )
                    )
                )
                continue
            }
            guard let presentation = presentations[file.id] else { continue }
            switch layout {
            case .unified:
                for item in presentation.unifiedItems {
                    if Task.isCancelled { return [] }
                    switch item {
                    case .header(let hunk, let index):
                        rows.append(
                            MergeReviewFlatRow(
                                id: "hunk:\(file.id):\(index)",
                                fileID: file.id,
                                language: language,
                                kind: .hunkHeader(
                                    title: Self.hunkTitle(hunk, index: index),
                                    topPadding: index == 0 ? 12 : 16
                                )
                            )
                        )
                    case .line(let lineRow):
                        rows.append(
                            MergeReviewFlatRow(
                                id: "line:\(file.id):\(lineRow.id)",
                                fileID: file.id,
                                language: language,
                                kind: .unified(lineRow.line)
                            )
                        )
                    }
                }
            case .sideBySide:
                for item in presentation.sideBySideItems {
                    if Task.isCancelled { return [] }
                    switch item {
                    case .header(let hunk, let index):
                        rows.append(
                            MergeReviewFlatRow(
                                id: "hunk:\(file.id):\(index)",
                                fileID: file.id,
                                language: language,
                                kind: .hunkHeader(
                                    title: Self.hunkTitle(hunk, index: index),
                                    topPadding: index == 0 ? 12 : 16
                                )
                            )
                        )
                    case .row(let row):
                        rows.append(
                            MergeReviewFlatRow(
                                id: "srow:\(file.id):\(row.id)",
                                fileID: file.id,
                                language: language,
                                kind: .side(row)
                            )
                        )
                    }
                }
            }
        }
        return rows
    }

    nonisolated private static func hunkTitle(_ hunk: DiffHunk, index: Int) -> String {
        let start = hunk.newCount == 0 ? hunk.oldStart : hunk.newStart
        let count = hunk.newCount == 0 ? hunk.oldCount : hunk.newCount
        let offset = min(max(count - 1, 0), 1_000_000_000)
        let (rawEnd, overflow) = start.addingReportingOverflow(offset)
        let endText = overflow ? "\(start)" : "\(rawEnd)"
        return "Chunk \(index + 1): Lines \(start) - \(endText)"
    }

    @ViewBuilder
    private func flatRowView(
        _ row: MergeReviewFlatRow,
        contentWidth: CGFloat,
        columnWidth: CGFloat,
        horizontalOffset: CGFloat
    ) -> some View {
        switch row.kind {
        case .fileHeader(let file, let index):
            fileHeaderRow(file, index: index)
                .frame(width: contentWidth)
        case .truncated:
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(KnotTheme.Fonts.body)
                Text(L10n.t("Diff 过大，仅显示前一部分内容"))
                    .font(KnotTheme.Fonts.bodyMedium)
                Spacer(minLength: 0)
            }
            .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(width: contentWidth, alignment: .leading)
            .background(KnotTheme.Colors.nimbleGroupOrange.opacity(0.10))
        case .notice(let title, let systemImage, let description):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 18))
                    .foregroundStyle(.tertiary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title)
                        .font(KnotTheme.Fonts.calloutSemibold)
                    Text(verbatim: description)
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 18)
            .frame(width: contentWidth, alignment: .leading)
        case .hunkHeader(let title, let topPadding):
            Text(verbatim: title)
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                .padding(.leading, 16)
                .padding(.top, topPadding)
                .padding(.bottom, 6)
                .frame(width: contentWidth, alignment: .leading)
        case .unified(let line):
            UnifiedDiffLineRow(line: line, language: row.language)
                .frame(width: contentWidth, alignment: .leading)
        case .side(let aligned):
            HStack(spacing: 0) {
                SideBySideCell(
                    line: aligned.left,
                    side: .old,
                    width: columnWidth,
                    language: row.language,
                    horizontalOffset: horizontalOffset
                )
                Rectangle()
                    .fill(KnotTheme.Colors.nimbleDivider)
                    .frame(width: 1)
                SideBySideCell(
                    line: aligned.right,
                    side: .new,
                    width: columnWidth,
                    language: row.language,
                    horizontalOffset: horizontalOffset
                )
            }
            .frame(width: contentWidth, alignment: .leading)
        }
    }

    private func fileHeaderRow(_ file: FileDiff, index: Int) -> some View {
        let path = displayPath(file)
        let reviewed = reviewedFilePaths.contains(path)
        return HStack(spacing: 8) {
            Text(verbatim: "\(index + 1)")
                .font(KnotTheme.Fonts.captionMediumMono)
                .foregroundStyle(.tertiary)
                .frame(width: 22, alignment: .trailing)
            FileTypeIcon(path: path, size: 14)
            Text(verbatim: file.displayPath)
                .font(KnotTheme.Fonts.bodyLargeSemiboldMono)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(file.displayPath)
            changeBadge(file)
            if !file.hunks.isEmpty {
                Text(verbatim: L10n.tFormat("%d 块", file.hunks.count))
                    .font(KnotTheme.Fonts.captionMediumMono)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            Button {
                toggleReviewed(path)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: reviewed ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 10, weight: .semibold))
                    Text(verbatim: reviewed ? L10n.t("已看") : L10n.t("标为已看"))
                        .font(KnotTheme.Fonts.captionMedium)
                }
                .foregroundStyle(
                    reviewed ? KnotTheme.Colors.nimblePositive : KnotTheme.Colors.nimbleTextSecondary
                )
                .padding(.horizontal, 6)
                .frame(height: 20)
                .background(
                    (reviewed ? KnotTheme.Colors.nimblePositive : KnotTheme.Colors.nimbleControlFill)
                        .opacity(reviewed ? 0.12 : 1),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .help(reviewed ? L10n.t("取消已看标记") : L10n.t("标为已看"))
            Text(verbatim: "+\(file.additions)")
                .font(KnotTheme.Fonts.smallSemiboldMono)
                .foregroundStyle(KnotTheme.Colors.nimblePositive)
            Text(verbatim: "-\(file.removals)")
                .font(KnotTheme.Fonts.smallSemiboldMono)
                .foregroundStyle(KnotTheme.Colors.nimbleNegative)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(KnotTheme.Colors.nimbleCardBackground)
        .overlay(alignment: .top) {
            if index > 0 {
                Rectangle()
                    .fill(KnotTheme.Colors.nimbleDivider)
                    .frame(height: 1)
            }
        }
    }

    private func displayPath(_ file: FileDiff) -> String {
        file.newPath.isEmpty ? file.oldPath : file.newPath
    }

    private func toggleReviewed(_ path: String) {
        guard !reviewScopeKey.isEmpty else { return }
        guard let file = rawFiles.first(where: { displayPath($0) == path }) else { return }
        let reviewed = !reviewedFilePaths.contains(path)
        if reviewed {
            reviewedFilePaths.insert(path)
        } else {
            reviewedFilePaths.remove(path)
        }
        MergeReviewViewedStore.setReviewed(
            reviewed,
            file: file,
            scopeKey: reviewScopeKey
        )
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
                        .font(KnotTheme.Fonts.microSemibold)
                    Text(L10n.t("已按关联整理：新增方法优先，相关修改紧随其后"))
                        .font(KnotTheme.Fonts.footnote)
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
        KnotMotion.withMotion(KnotMotion.modalSpring) {
            phase = .preview
        }
        loadReview(source: source, target: target)
    }

    private func resetToConfirm() {
        horizontalPanOffset = 0
        loadToken &+= 1
        loadTask?.cancel()
        loadTask = nil
        organizeTask?.cancel()
        organizeTask = nil
        isOrganizing = false
        cancelRendering()
        resetReferenceAnalysis()
        reviewedFilePaths.removeAll()
        reviewScopeKey = ""
        previewMode = .modules
        assistant.reset()
        isLoading = false
        loadError = nil
        KnotMotion.withMotion(KnotMotion.modalSpring) {
            phase = .confirm
        }
    }

    private func close() {
        horizontalPanOffset = 0
        loadToken &+= 1
        loadTask?.cancel()
        loadTask = nil
        organizeTask?.cancel()
        organizeTask = nil
        isOrganizing = false
        cancelRendering()
        resetReferenceAnalysis()
        assistant.reset()
        model.dismissMergeReview()
    }

    private func closeForRepositoryChange() {
        horizontalPanOffset = 0
        loadToken &+= 1
        loadTask?.cancel()
        loadTask = nil
        organizeTask?.cancel()
        organizeTask = nil
        isOrganizing = false
        cancelRendering()
        resetReferenceAnalysis()
        reviewedFilePaths.removeAll()
        reviewScopeKey = ""
        previewMode = .modules
        assistant.reset()
        model.dismissMergeReview()
    }

    private func loadReview(source: RefInfo, target: RefInfo) {
        horizontalPanOffset = 0
        loadToken &+= 1
        let token = loadToken
        loadTask?.cancel()
        organizeTask?.cancel()
        organizeTask = nil
        isOrganizing = false
        cancelRendering()
        resetReferenceAnalysis()
        reviewedFilePaths.removeAll()
        previewMode = .modules
        let scopeKey = MergeReviewViewedStore.scopeKey(
            repositoryPath: model.repositoryURL.path,
            sourceRef: source.fullName,
            targetRef: target.fullName
        )
        reviewScopeKey = scopeKey
        isLoading = true
        loadError = nil
        reviewDiff = nil
        rawFiles = []
        sortedRawFiles = []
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
                let sortWorker = Task.detached(priority: .userInitiated) {
                    MergeReviewOrganizer.sortByNameAndType(diff.files)
                }
                let sortedFiles = await withTaskCancellationHandler {
                    await sortWorker.value
                } onCancel: {
                    sortWorker.cancel()
                }
                try Task.checkCancellation()
                guard token == loadToken, !Task.isCancelled else { return }
                sortedRawFiles = sortedFiles
                organizedFiles = []
                selectedFileID = sortedRawFiles.first?.id
                reviewedFilePaths = MergeReviewViewedStore.reviewedPaths(
                    files: diff.files,
                    scopeKey: scopeKey
                )
                isLoading = false
                // Show the default-sorted raw diff immediately, then organize
                // hunks/files in the background when the toggle is on.
                refreshFlatContent()
                startOrganizing(token: token)
                previewMode = .modules
                startReferenceAnalysisIfNeeded()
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

    private func cancelRendering() {
        renderGeneration &+= 1
        renderTask?.cancel()
        renderTask = nil
        presentations = [:]
        flatRows = []
        isRenderingDiff = false
    }

    /// Rebuilds presentation rows for the current files, layout and ordering.
    /// Small diffs are built synchronously so toggling the layout/organize
    /// switch refreshes the file anchor list and diff pane in the same frame;
    /// large diffs build both presentations and flattened rows off the main
    /// actor with cooperative cancellation.
    private func refreshFlatContent() {
        renderGeneration &+= 1
        let generation = renderGeneration
        renderTask?.cancel()
        renderTask = nil
        let files = displayedFiles
        guard !files.isEmpty else {
            presentations = [:]
            flatRows = []
            isRenderingDiff = false
            selectedFileID = nil
            return
        }
        let totalLines = files.reduce(0) { $0 + DiffPresentation.lineCount(of: $1) }
        if totalLines <= 2_500 {
            var built: [String: DiffPresentation] = [:]
            built.reserveCapacity(files.count)
            for file in files {
                built[file.id] = DiffPresentation(file: file)
            }
            presentations = built
            scheduleFlatRows(files: files, presentations: built, layout: layout, generation: generation)
        } else {
            isRenderingDiff = true
            renderTask = Task {
                let worker = Task.detached(priority: .userInitiated) { () -> [String: DiffPresentation] in
                    var result: [String: DiffPresentation] = [:]
                    result.reserveCapacity(files.count)
                    for (index, file) in files.enumerated() {
                        if index % 64 == 0, Task.isCancelled { return [:] }
                        result[file.id] = DiffPresentation(file: file)
                    }
                    return result
                }
                let built = await withTaskCancellationHandler(
                    operation: { await worker.value },
                    onCancel: { worker.cancel() }
                )
                guard !Task.isCancelled, generation == renderGeneration, !built.isEmpty else { return }
                presentations = built
                scheduleFlatRows(files: files, presentations: built, layout: layout, generation: generation)
            }
        }
        if let current = selectedFileID, files.contains(where: { $0.id == current }) == false {
            selectedFileID = files.first?.id
        } else if selectedFileID == nil {
            selectedFileID = files.first?.id
        }
    }

    /// Rebuilds flat diff rows for a layout switch without rebuilding
    /// presentations or sorting files.
    private func refreshFlatRows(using presentations: [String: DiffPresentation]) {
        guard !displayedFiles.isEmpty else { return }
        renderGeneration &+= 1
        let generation = renderGeneration
        renderTask?.cancel()
        renderTask = nil
        let files = displayedFiles
        scheduleFlatRows(files: files, presentations: presentations, layout: layout, generation: generation)
    }

    private func scheduleFlatRows(
        files: [FileDiff],
        presentations: [String: DiffPresentation],
        layout: PreviewLayout,
        generation: Int
    ) {
        let totalLines = files.reduce(0) { $0 + DiffPresentation.lineCount(of: $1) }
        if totalLines <= 2_500 {
            flatRows = Self.makeFlatRows(files: files, presentations: presentations, layout: layout)
            isRenderingDiff = false
            requestScrollToSelectedFile()
            return
        }
        isRenderingDiff = true
        let worker = Task.detached(priority: .userInitiated) { () -> [MergeReviewFlatRow] in
            if Task.isCancelled { return [] }
            return Self.makeFlatRows(files: files, presentations: presentations, layout: layout)
        }
        renderTask = Task {
            let built = await withTaskCancellationHandler(
                operation: { await worker.value },
                onCancel: { worker.cancel() }
            )
            guard !Task.isCancelled, generation == renderGeneration, !built.isEmpty else { return }
            flatRows = built
            isRenderingDiff = false
            requestScrollToSelectedFile()
        }
    }

    private func requestScrollToSelectedFile() {
        guard let selectedFileID else { return }
        scrollRequestFileID = selectedFileID
        scrollRequestID = UUID()
    }

    private func startOrganizing(token: Int) {
        guard organizeHunks, organizedFiles.isEmpty, !rawFiles.isEmpty else { return }
        organizeTask?.cancel()
        isOrganizing = true
        let files = rawFiles
        let requestToken = token
        organizeTask = Task {
            let worker = Task.detached(priority: .userInitiated) {
                MergeReviewOrganizer.organize(files)
            }
            let organized = await withTaskCancellationHandler(
                operation: { await worker.value },
                onCancel: { worker.cancel() }
            )
            guard requestToken == loadToken, !Task.isCancelled else { return }
            organizedFiles = organized
            isOrganizing = false
            organizeTask = nil
            refreshFlatContent()
            if let current = selectedFileID, organized.contains(where: { $0.id == current }) == false {
                selectedFileID = organized.first?.id
            } else if selectedFileID == nil {
                selectedFileID = organized.first?.id
            }
        }
    }

    private func reconcileSelections() {
        guard let current = currentBranch else { return }
        if branch(for: sourceID) == nil {
            sourceID = current.id
        }
        if branch(for: targetID) == nil {
            targetID = defaultTarget(for: current).id
        }
    }

    private func defaultTarget(for current: RefInfo) -> RefInfo {
        if let remoteMain = RefSelection.remoteMainBranch(in: model.snapshot.refs) {
            return remoteMain
        }
        ensureCache()
        let localMain = cache.localBranches.first {
            !$0.isHead && RefSelection.mainBranchRank($0.shortName) < Int.max
        }
        return localMain ?? current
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
        let organized = organizeHunks && !organizedFiles.isEmpty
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

// MARK: - Flat diff rows

/// One flattened row rendered by the all-files merge-review diff pane. File
/// headers carry a `file:<id>` row id used by the left anchor list.
private struct MergeReviewFlatRow: Identifiable {
    enum Kind {
        case fileHeader(FileDiff, Int)
        case truncated
        case notice(title: String, systemImage: String, description: String)
        case hunkHeader(title: String, topPadding: CGFloat)
        case unified(DiffLine)
        case side(AlignedDiffRow)
    }

    let id: String
    let fileID: String
    let language: SyntaxLanguage
    let kind: Kind
}

// MARK: - File row

private struct MergeReviewFileRow: View {
    let file: FileDiff
    let index: Int
    let isSelected: Bool
    var isReviewed = false
    var onToggleReviewed: (() -> Void)?
    @State private var isHovered = false

    private var fullPath: String {
        file.newPath.isEmpty ? file.oldPath : file.newPath
    }

    /// The anchor list stays compact and shows only the file name; the full
    /// repository-relative path remains available via the hover tooltip.
    private var fileName: String {
        (fullPath as NSString).lastPathComponent
    }

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Text(verbatim: "\(index + 1)")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 18, alignment: .trailing)
                .padding(.top, 2)

            FileTypeIcon(path: fullPath, size: 13)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: fileName)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(fullPath)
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
                .font(KnotTheme.Fonts.captionMediumMono)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let onToggleReviewed {
                Button(action: onToggleReviewed) {
                    Image(systemName: isReviewed ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(
                            isReviewed
                                ? KnotTheme.Colors.nimblePositive
                                : KnotTheme.Colors.nimbleTextTertiary
                        )
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isReviewed ? L10n.t("取消已看标记") : L10n.t("标为已看"))
                .accessibilityLabel(Text(verbatim: isReviewed ? L10n.t("已看") : L10n.t("标为已看")))
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                .fill(
                    isSelected
                        ? KnotTheme.Colors.nimbleSelection
                        : (isHovered ? KnotTheme.Colors.nimbleHoverFill : Color.clear)
                )
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .knotHoverAnimation(isHovered)
    }
}

// MARK: - 独立窗口拖动

/// 仅拦截非交互标题区域的按下事件并交给窗口执行拖动，保证按钮等控件仍可正常点击。
struct MergeReviewWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> MergeReviewWindowDragView {
        MergeReviewWindowDragView()
    }

    func updateNSView(_ nsView: MergeReviewWindowDragView, context: Context) {}
}

final class MergeReviewWindowDragView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent,
              event.type == .leftMouseDown,
              let superview,
              bounds.contains(convert(point, from: superview)) else {
            return nil
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}
