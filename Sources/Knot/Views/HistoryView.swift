import AppKit
import DesignSystem
import GitKit
import RepoKit
import SwiftUI

/// Nimble 0.0.49 style commit history.
///
/// A single full-width list (no header, no avatar, no second metadata line).
/// Every row is a fixed 30pt band:
///
/// 1. a commit-graph gutter (`Canvas`, lane lines with colour gradients and a
///    solid 4pt node),
/// 2. up to three inline branch/tag capsules (10pt semibold white text),
/// 3. the commit subject (12pt regular, single line, `layoutPriority(1)`),
/// 4. a flexible spacer,
/// 5. the right-aligned date (`Today, 9:47` / `Yesterday, 19:45` /
///    `Nov 27 at 15:15`).
///
/// Geometry targets a 1200×700 window:
/// row 30pt, lane pitch 16pt with 9pt gutter padding, row inset 6pt, 17pt
/// trailing reserve for the scroller, 18pt-tall capsules.
struct HistoryView: View {
    @ObservedObject var model: RepoViewModel
    @AppStorage("settings.hideCommitAuthor") private var hideCommitAuthor = false
    @AppStorage("settings.appLanguage") private var appLanguage = AppLanguage.systemDefault.rawValue
    @AppStorage("settings.commitDetailPosition") private var commitDetailPosition = CommitDetailPosition.bottom.rawValue
    private static let dateFormatterLock = NSLock()
    private static var dateFormatters: [String: RelativeCommitDateFormatter] = [:]

    private static func sharedDateFormatter() -> RelativeCommitDateFormatter {
        let language = L10n.current.rawValue
        dateFormatterLock.lock()
        defer { dateFormatterLock.unlock() }
        if let cached = dateFormatters[language] { return cached }
        let formatter = RelativeCommitDateFormatter()
        dateFormatters[language] = formatter
        return formatter
    }

    @State private var commitDateFormatter = HistoryView.sharedDateFormatter()

    @State private var isLoadMoreHovered = false
    @State private var isAuthorFilterHovered = false
    @State private var isSearchHovered = false
    @State private var messageSearchText = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var searchGeneration = 0
    @State private var isSearchingHistory = false
    @FocusState private var searchFieldFocused: Bool
    @State private var pendingReset: PendingReset?
    @Environment(\.colorScheme) private var colorScheme

    private struct PendingReset: Identifiable {
        let commit: Commit
        let mode: ResetMode
        var id: String { "\(commit.oid)-\(mode.rawValue)" }
    }

    /// Resolves one palette slot per visible author so two people never share
    /// a capsule colour by accident. Hashing gives a stable starting slot;
    /// linear probing only resolves collisions within the current author set.
    private var authorColors: [String: Color] {
        var used: Set<Int> = []
        var result: [String: Color] = [:]
        for author in model.historyAuthors {
            let identity = author.email.isEmpty ? author.name : author.email
            let key = AuthorBadgeStyle.key(identity)
            var index = AuthorBadgeStyle.index(for: key)
            while used.contains(index) && used.count < AuthorBadgeStyle.paletteCount {
                index = (index + 1) % AuthorBadgeStyle.paletteCount
            }
            used.insert(index)
            result[key] = AuthorBadgeStyle.color(at: index, dark: colorScheme == .dark)
        }
        return result
    }

    private enum Metrics {
        /// Fixed Nimble row height.
        static let rowHeight: CGFloat = 30
        /// 8pt of air above the first row.
        static let topPadding: CGFloat = 8
        /// Commit-graph lane pitch (measured: nodes are exactly 16pt apart).
        static let laneWidth: CGFloat = 16
        /// Horizontal padding around the lane columns.
        static let gutterPadding: CGFloat = 9
        /// Row content inset from the window's content edge.
        static let rowInset: CGFloat = 6
        /// Space reserved on the right for the (overlay) scroll indicator.
        static let scrollerReserve: CGFloat = 17
        /// Selection band.
        static let highlightInset: CGFloat = 6
        static let highlightRadius: CGFloat = 6
        /// Gap between two adjacent ref capsules.
        static let capsuleSpacing: CGFloat = 4
        /// Gap between the graph gutter and the commit subject.
        static let titleLeading: CGFloat = 5
        /// Trailing gap before the date column.
        static let dateLeading: CGFloat = 8

        /// Gutter width for a row spanning `laneCount` lanes.
        static func gutterWidth(laneCount: Int) -> CGFloat {
            gutterPadding * 2 + laneWidth * CGFloat(max(laneCount, 1))
        }
    }

    /// Keeps row hover local so moving the pointer between commits never
    /// invalidates the whole history list/body.
    private struct HistoryRowHoverContainer<Content: View>: View {
        let isSelected: Bool
        let statusTint: Color?
        let content: Content
        @State private var isHovered = false

        init(isSelected: Bool, statusTint: Color?, @ViewBuilder content: () -> Content) {
            self.isSelected = isSelected
            self.statusTint = statusTint
            self.content = content()
        }

        var body: some View {
            content
                .background {
                    RoundedRectangle(cornerRadius: Metrics.highlightRadius, style: .continuous)
                        .fill(rowFill)
                        .padding(.horizontal, Metrics.highlightInset)
                }
                .onHover { isHovered = $0 }
        }

        private var rowFill: Color {
            if isSelected { return KnotTheme.Colors.nimbleListHighlight }
            if isHovered { return KnotTheme.Colors.nimbleListHighlight.opacity(0.45) }
            if let statusTint {
                // Soft row wash makes local-only / remote-only commits stand out
                // without competing with the selection highlight.
                return statusTint.opacity(0.065)
            }
            return .clear
        }
    }

    // MARK: - Body

    var body: some View {
        Group {
            if detailPosition == .trailing {
                trailingLayout
            } else {
                bottomLayout
            }
        }
        .background(KnotTheme.Colors.nimbleBackground)
        .confirmationDialog(
            Text(L10n.t(resetTitle)),
            isPresented: Binding(
                get: { pendingReset != nil },
                set: { if !$0 { pendingReset = nil } }
            ),
            presenting: pendingReset
        ) { pending in
            Button("重置", role: .destructive) {
                let commit = pending.commit
                let mode = pending.mode
                pendingReset = nil
                Task { await model.reset(to: commit, mode: mode) }
            }
            Button("取消", role: .cancel) { pendingReset = nil }
        } message: { pending in
            Text(resetMessage(for: pending))
        }
        .onChange(of: appLanguage) { _, _ in
            commitDateFormatter = HistoryView.sharedDateFormatter()
        }
        .onAppear {
            messageSearchText = model.historyMessageQuery ?? ""
        }
        .onDisappear {
            searchTask?.cancel()
            isSearchingHistory = false
        }
        .onChange(of: model.historyMessageQuery) { _, query in
            let target = query ?? ""
            if messageSearchText.trimmingCharacters(in: .whitespacesAndNewlines) != target {
                messageSearchText = target
            }
        }
    }

    private var detailPosition: CommitDetailPosition {
        CommitDetailPosition(rawValue: commitDetailPosition) ?? .bottom
    }

    /// The history column shared by both detail presentations. Keeping the
    /// filter bar and list together lets the native split view resize the
    /// drawer without rebuilding either pane on every drag event.
    private var historyContent: some View {
        VStack(spacing: 0) {
            historyFilterBar
            historyList
        }
    }

    /// Bottom drawer. `ResizableSplitView` performs the drag in AppKit and
    /// sizes its panes by frame, so changing the height no longer re-evaluates
    /// the SwiftUI history list on every mouse event (the source of the flash).
    @ViewBuilder
    private var bottomLayout: some View {
        if let commit = model.selectedCommit {
            ResizableSplitView(
                axis: .horizontal,
                primary: historyContent,
                secondary: CommitDetailDrawer(model: model, commit: commit),
                initialSecondarySize: 300,
                minimumSecondarySize: 180,
                maximumSecondarySize: 620,
                primaryMinimumSize: 160,
                showsResizeHandle: true
            )
        } else {
            historyContent
        }
    }

    /// Full-height inspector beside the commit list, with the same file list
    /// and read-only diff used by the bottom presentation.
    @ViewBuilder
    private var trailingLayout: some View {
        if let commit = model.selectedCommit {
            ResizableSplitView(
                axis: .vertical,
                primary: historyContent,
                secondary: CommitDetailDrawer(model: model, commit: commit, isCompact: true),
                initialSecondarySize: 420,
                minimumSecondarySize: 380,
                maximumSecondarySize: 720,
                primaryMinimumSize: 320,
                showsResizeHandle: true
            )
        } else {
            historyContent
        }
    }

    private var resetTitle: String {
        guard let pending = pendingReset else { return "重置到此提交？" }
        switch pending.mode {
        case .soft: return "Soft 重置到此提交？"
        case .mixed: return "Mixed 重置到此提交？"
        case .hard: return "Hard 重置到此提交？"
        }
    }

    private func resetMessage(for pending: PendingReset) -> String {
        let short = pending.commit.shortOID
        switch pending.mode {
        case .soft:
            return L10n.tFormat("HEAD 将移动到 %@，暂存区和工作区改动会保留。", short)
        case .mixed:
            return L10n.tFormat("HEAD 将移动到 %@，暂存区会重置，工作区改动会保留。", short)
        case .hard:
            return L10n.tFormat(
                "HEAD 将移动到 %@，暂存区和工作区的所有未提交改动都会被丢弃。可在短时间内撤销。",
                short
            )
        }
    }

    @ViewBuilder
    private var historyFilterBar: some View {
        let isFiltered = model.historyAuthorEmail != nil
        HStack(spacing: 8) {
            Menu {
                Button {
                    Task { await model.setHistoryAuthorFilter(nil) }
                } label: {
                    if model.historyAuthorEmail == nil {
                        Label(L10n.t("全部作者"), systemImage: "checkmark")
                    } else {
                        Text(L10n.t("全部作者"))
                    }
                }
                if !model.historyAuthors.isEmpty {
                    Divider()
                    ForEach(model.historyAuthors) { author in
                        Button {
                            Task { await model.setHistoryAuthorFilter(author) }
                        } label: {
                            if model.historyAuthorEmail == author.email {
                                Label(author.name, systemImage: "checkmark")
                            } else {
                                Text(author.name)
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isFiltered ? "person.crop.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(
                            isFiltered
                                ? KnotTheme.Colors.nimbleModified
                                : KnotTheme.Colors.nimbleTextSecondary
                        )
                    Text(L10n.t("作者"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                    Text(model.historyAuthorName ?? L10n.t("全部作者"))
                        .font(.system(size: 11.5, weight: isFiltered ? .semibold : .medium))
                        .foregroundStyle(
                            isFiltered
                                ? KnotTheme.Colors.nimbleModified
                                : KnotTheme.Colors.nimbleTextPrimary
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 150, alignment: .leading)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(
                            isFiltered
                                ? KnotTheme.Colors.nimbleModified.opacity(0.7)
                                : KnotTheme.Colors.nimbleTextTertiary
                        )
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    Capsule().fill(
                        isFiltered
                            ? KnotTheme.Colors.nimbleModified.opacity(0.12)
                            : (isAuthorFilterHovered
                                ? KnotTheme.Colors.nimbleHoverFill
                                : KnotTheme.Colors.nimbleCardBackground)
                    )
                )
                .overlay(
                    Capsule().strokeBorder(
                        isFiltered
                            ? KnotTheme.Colors.nimbleModified.opacity(0.38)
                            : (isAuthorFilterHovered
                                ? KnotTheme.Colors.nimbleModified.opacity(0.22)
                                : KnotTheme.Colors.nimbleCardBorder),
                        lineWidth: isFiltered ? 0.8 : 0.55
                    )
                )
                .contentShape(Capsule())
                .onHover { hovering in
                    isAuthorFilterHovered = hovering
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L10n.t("按提交作者筛选历史"))
            .accessibilityLabel(Text("按提交作者筛选历史"))
            .accessibilityValue(Text(model.historyAuthorName ?? L10n.t("全部作者")))

            if isFiltered {
                Button {
                    Task { await model.setHistoryAuthorFilter(nil) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                        Text(L10n.t("清除筛选"))
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        Capsule().fill(KnotTheme.Colors.nimbleModified.opacity(0.08))
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            KnotTheme.Colors.nimbleModified.opacity(0.20),
                            lineWidth: 0.5
                        )
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(L10n.t("清除作者筛选"))
                .accessibilityLabel(Text("清除作者筛选"))
            }

            Spacer(minLength: 0)
                .contentShape(Rectangle())
                .onTapGesture { searchFieldFocused = false }

            if let total = model.snapshot.totalCommits, total > 0 {
                Text(verbatim: commitProgress(loaded: model.snapshot.commits.count, total: total))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .help(L10n.t("已加载提交数 / 历史总数"))
            }

            messageSearchField
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(KnotTheme.Colors.nimbleBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)
        }
    }

    private var messageSearchField: some View {
        let isActive = searchFieldFocused
        return HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(
                    isActive ? KnotTheme.Colors.nimbleModified : KnotTheme.Colors.nimbleTextTertiary
                )
            TextField(L10n.t("搜索提交说明…"), text: $messageSearchText)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .focused($searchFieldFocused)
                .onSubmit {
                    scheduleMessageSearch(messageSearchText, immediate: true)
                }
            if isSearchingHistory {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 12, height: 12)
            }
            if !messageSearchText.isEmpty {
                Button {
                    messageSearchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.t("清除搜索"))
                .accessibilityLabel(Text(L10n.t("清除搜索")))
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .frame(minWidth: 140, idealWidth: 200, maxWidth: 230)
        .background(
            Capsule().fill(
                isActive
                    ? KnotTheme.Colors.nimbleModified.opacity(0.10)
                    : (isSearchHovered
                        ? KnotTheme.Colors.nimbleHoverFill
                        : KnotTheme.Colors.nimbleCardBackground)
            )
        )
        .overlay(
            Capsule().strokeBorder(
                isActive
                    ? KnotTheme.Colors.nimbleModified.opacity(0.38)
                    : (isSearchHovered
                        ? KnotTheme.Colors.nimbleModified.opacity(0.22)
                        : KnotTheme.Colors.nimbleCardBorder),
                lineWidth: isActive ? 0.8 : 0.55
            )
        )
        .contentShape(Capsule())
        .onHover { isSearchHovered = $0 }
        .onChange(of: messageSearchText) { _, newValue in
            let normalized = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            scheduleMessageSearch(newValue, immediate: normalized.isEmpty)
        }
        .help(L10n.t("按提交说明搜索历史"))
        .accessibilityLabel(Text(L10n.t("按提交说明搜索历史")))
    }

    private func scheduleMessageSearch(_ raw: String, immediate: Bool) {
        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = normalized.isEmpty ? nil : normalized
        guard target != model.historyMessageQuery else {
            isSearchingHistory = false
            return
        }
        isSearchingHistory = true
        searchTask = Task { @MainActor in
            if !immediate {
                try? await Task.sleep(nanoseconds: 220_000_000)
            }
            guard !Task.isCancelled else { return }
            await model.setHistoryMessageQuery(target)
            guard !Task.isCancelled, generation == searchGeneration else { return }
            isSearchingHistory = false
        }
    }

    @ViewBuilder
    private var historyList: some View {
        let graph = model.historyGraph
        let searchQuery = model.historyMessageQuery

        if graph.isEmpty {
            VStack(spacing: 0) {
                ContentUnavailableView {
                    Label {
                        if let searchQuery, !searchQuery.isEmpty {
                            Text(L10n.t("没有匹配的提交"))
                        } else if model.snapshot.hasMoreCommits {
                            Text(L10n.t(model.historyCurrentBranchOnly
                                 ? "当前页没有当前分支的提交"
                                 : "当前页没有提交"))
                        } else {
                            Text(L10n.t(model.historyCurrentBranchOnly
                                 ? "当前分支还没有提交"
                                 : "还没有提交"))
                        }
                    } icon: {
                        HistoryGraphGlyph(color: .secondary)
                            .frame(width: 40, height: 40)
                    }
                } description: {
                    if let searchQuery, !searchQuery.isEmpty {
                        Text(L10n.tFormat("没有提交说明包含“%@”的提交。", searchQuery))
                    } else if model.snapshot.hasMoreCommits {
                        Text(L10n.t(model.historyCurrentBranchOnly
                             ? "继续加载更早的提交，或关闭“只看当前分支”查看全部。"
                             : "继续加载更早的提交。"))
                    } else {
                        Text(L10n.t(model.historyCurrentBranchOnly
                             ? "当前分支的历史会显示在这里。"
                             : "提交之后历史会显示在这里。"))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // A branch filter can hide every commit in the first page even
                // though older commits exist further down the repository.
                if model.snapshot.hasMoreCommits {
                    loadMoreRow
                } else if model.snapshot.historyLimitReached {
                    historyLimitRow
                }
            }
        } else {
            let references = model.historyReferences
            let colors = authorColors
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(graph.indices, id: \.self) { index in
                        commitRow(
                            graph[index],
                            isFirstRow: index == 0,
                            isLastRow: index == graph.count - 1
                                && !model.snapshot.hasMoreCommits,
                            references: references,
                            authorColors: colors
                        )
                    }

                    if model.snapshot.hasMoreCommits {
                        loadMoreRow
                    } else if model.snapshot.historyLimitReached {
                        historyLimitRow
                    }
                }
                .padding(.top, Metrics.topPadding)
            }
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { searchFieldFocused = false })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Load more

    /// History is a bounded window: git is asked for one page at a time so a
    /// repository with thousands of commits opens instantly. The footer only
    /// exists while another page is available.
    private var historyLimitRow: some View {
        Text(L10n.tFormat(
            "已加载上限 %@ 条提交；更多历史请在仓库中按文件或分支筛选。",
            String(HistoryPagination.maxLoadedCommits)
        ))
        .font(.system(size: 11.5))
        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
    }

    private var loadMoreRow: some View {
        Button {
            Task { await model.loadMoreHistory() }
        } label: {
            HStack(spacing: 6) {
                if model.isLoadingMoreHistory {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 12, height: 12)
                    Text("Loading…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text("Load more commits")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                if let total = model.snapshot.totalCommits, total > 0 {
                    Text(verbatim: "·")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(verbatim: commitProgress(loaded: model.snapshot.commits.count, total: total))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background {
                Capsule()
                    .fill(
                        isLoadMoreHovered
                            ? KnotTheme.Colors.nimbleListHighlight.opacity(0.55)
                            : KnotTheme.Colors.nimbleCardBackground
                    )
            }
            .overlay {
                Capsule()
                    .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.6)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(model.isLoadingMoreHistory)
        .onHover { isLoadMoreHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isLoadMoreHovered)
        .help(L10n.t("Load more commits"))
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .padding(.bottom, 14)
    }

    /// "200 / 1,284" — loaded rows against the whole history.
    private func commitProgress(loaded: Int, total: Int) -> String {
        "\(loaded.formatted()) / \(total.formatted())"
    }

    // MARK: - Row

    private func commitRow(
        _ row: CommitGraphRow,
        isFirstRow: Bool,
        isLastRow: Bool,
        references: HistoryReferencePresentation,
        authorColors: [String: Color]
    ) -> some View {
        let commit = row.commit
        let isSelected = model.selectedCommit?.oid == commit.oid
        let isUnpulled = model.isUnpulled(commit)
        let isUnpushed = !isUnpulled && model.isUnpushed(commit)
        let nodeColor = KnotTheme.Colors.nimbleGraphColor(row.colorIndex)
        let statusTint: Color? = isUnpulled
            ? KnotTheme.Colors.nimbleModified
            : (isUnpushed ? KnotTheme.Colors.nimbleGroupOrange : nil)
        let subjectColor = statusTint ?? KnotTheme.Colors.nimbleTextPrimary

        return HistoryRowHoverContainer(isSelected: isSelected, statusTint: statusTint) {
            HStack(spacing: 0) {
            CommitGraphGutter(
                row: row,
                width: Metrics.gutterWidth(laneCount: row.laneCount),
                height: Metrics.rowHeight,
                isFirstRow: isFirstRow,
                isLastRow: isLastRow
            )

            refCapsules(for: commit, tint: nodeColor, references: references)

            if isUnpushed {
                historyStatusBadge(
                    title: L10n.t("未推送"),
                    systemImage: "arrow.up",
                    tint: KnotTheme.Colors.nimbleGroupOrange,
                    help: L10n.t("此提交尚未推送到远端")
                )
            }

            if isUnpulled {
                historyStatusBadge(
                    title: L10n.t("未拉取"),
                    systemImage: "arrow.down",
                    tint: KnotTheme.Colors.nimbleModified,
                    help: L10n.t("此提交尚未拉取到本地")
                )
            }

            Text(highlightedSubject(commit.subject, query: model.historyMessageQuery))
                .font(KnotTheme.Fonts.nimbleHistoryTitle)
                .foregroundStyle(subjectColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
                .padding(.leading, Metrics.titleLeading)

            if !hideCommitAuthor, !commit.authorName.isEmpty {
                let authorKey = AuthorBadgeStyle.key(
                    commit.authorEmail.isEmpty ? commit.authorName : commit.authorEmail
                )
                let tint = authorColors[authorKey] ?? AuthorBadgeStyle.color(for: authorKey, dark: colorScheme == .dark)
                Text(commit.authorName)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(tint.opacity(0.10))
                    )
                    .overlay(
                        Capsule().strokeBorder(tint.opacity(0.16), lineWidth: 0.5)
                    )
                    .padding(.leading, 6)
                    .help(commit.authorEmail)
            }

            Spacer(minLength: Metrics.dateLeading)

            Text(commitDateFormatter.string(for: commit.authorDate))
                .font(KnotTheme.Fonts.nimbleHistoryDate)
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                .lineLimit(1)
                .fixedSize()
        }
            .padding(.leading, Metrics.rowInset)
            .padding(.trailing, Metrics.scrollerReserve)
            .frame(height: Metrics.rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                searchFieldFocused = false
                Task { await model.selectCommit(commit) }
            }
            .knotContextMenu(commitMenuGroups(for: commit))
        }
    }

    private func commitMenuGroups(for commit: Commit) -> [KnotContextMenuGroup] {
        let copyItems = [
            KnotContextMenuItem(L10n.t("复制 SHA"), systemImage: "doc.on.doc") {
                Self.copyToPasteboard(commit.oid)
            },
            KnotContextMenuItem(L10n.t("复制短 SHA"), systemImage: "number") {
                Self.copyToPasteboard(commit.shortOID)
            },
        ]
        let resetItems = ResetMode.allCases.map { mode in
            KnotContextMenuItem(
                mode.displayName,
                systemImage: resetMenuIcon(mode),
                role: mode == .hard ? .destructive : .normal
            ) {
                pendingReset = PendingReset(commit: commit, mode: mode)
            }
        }
        return [
            KnotContextMenuGroup([
                KnotContextMenuItem(L10n.t("Commit details"), systemImage: "info.circle") {
                    model.loadCommitDetail(commit)
                }
            ]),
            KnotContextMenuGroup(copyItems),
            KnotContextMenuGroup(resetItems),
        ]
    }

    private func resetMenuIcon(_ mode: ResetMode) -> String {
        switch mode {
        case .soft: return "arrow.counterclockwise.circle"
        case .mixed: return "arrow.counterclockwise"
        case .hard: return "exclamationmark.triangle"
        }
    }

    /// Compact colored capsule used for local-only / remote-only History rows.
    private func historyStatusBadge(
        title: String,
        systemImage: String,
        tint: Color,
        help: String
    ) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 8, weight: .bold))
            Text(verbatim: title)
                .font(.system(size: 9.5, weight: .semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .frame(height: 18)
        .background(
            Capsule()
                .fill(tint.opacity(0.16))
        )
        .overlay(
            Capsule()
                .strokeBorder(tint.opacity(0.36), lineWidth: 0.6)
        )
        .padding(.leading, 5)
        .fixedSize()
        .help(help)
        .accessibilityLabel(Text(verbatim: title))
    }

    /// Highlights literal case-insensitive matches of the active search query
    /// inside a commit subject.
    private func highlightedSubject(_ subject: String, query: String?) -> AttributedString {
        let display = subject.isEmpty ? L10n.t("(无提交信息)") : subject
        guard let query, !query.isEmpty, !subject.isEmpty else {
            return AttributedString(display)
        }
        var result = AttributedString()
        var cursor = subject.startIndex
        while cursor < subject.endIndex,
              let range = subject.range(
                  of: query,
                  options: [.caseInsensitive],
                  range: cursor..<subject.endIndex
              ) {
            result += AttributedString(String(subject[cursor..<range.lowerBound]))
            var match = AttributedString(String(subject[range]))
            match.backgroundColor = KnotTheme.Colors.nimbleModified.opacity(0.24)
            match.foregroundColor = KnotTheme.Colors.nimbleModified
            result += match
            cursor = range.upperBound
        }
        result += AttributedString(String(subject[cursor...]))
        return result
    }

    // MARK: - Ref capsules

    /// Up to three inline capsules right after the graph gutter. Their colour
    /// follows the commit's lane colour (that is what Nimble does: the capsule
    /// of a ref matches the dot of its commit); tags use Nimble's orange.
    @ViewBuilder
    private func refCapsules(for commit: Commit, tint: Color, references: HistoryReferencePresentation) -> some View {
        let refs = references.displayRefs(for: commit)
        if !refs.isEmpty {
            HStack(spacing: Metrics.capsuleSpacing) {
                ForEach(refs, id: \.self) { ref in
                    RefCapsule(name: ref.name, tint: ref.isTag ? KnotTheme.Colors.nimbleGroupOrange : tint)
                }
            }
        }
    }

    // MARK: - Helpers

    private static func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

// MARK: - Ref capsule

/// Small branch/tag pill: 18pt high, fully rounded ends, 10pt semibold white.
///
/// The 1200×700 reference measures an 18pt band with 7pt side padding; the
/// ends are true semicircles, so the background is a `Capsule`.
private struct RefCapsule: View {
    private enum Metrics {
        static let horizontalPadding: CGFloat = 7
        static let verticalPadding: CGFloat = 3
    }

    let name: String
    let tint: Color

    var body: some View {
        Text(name)
            .font(KnotTheme.Fonts.nimbleRefCapsule)
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, Metrics.horizontalPadding)
            .padding(.vertical, Metrics.verticalPadding)
            .background {
                Capsule()
                    .fill(tint)
            }
            .fixedSize()
            .help(name)
    }
}

// MARK: - Author badge

/// Stable per-person tint for the compact author capsule in History.
///
/// `Swift.Hashable` is seeded per process, so it must not be used here: the
/// same author would change colour after relaunching Knot. FNV-1a over the
/// author's e-mail (or name when the e-mail is empty) gives a deterministic
/// index into a small, readable palette.
enum AuthorBadgeStyle {
    private static let palette: [Color] = [
        Color(red: 0.16, green: 0.38, blue: 0.78),
        Color(red: 0.12, green: 0.48, blue: 0.30),
        Color(red: 0.68, green: 0.38, blue: 0.08),
        Color(red: 0.49, green: 0.29, blue: 0.72),
        Color(red: 0.68, green: 0.20, blue: 0.34),
        Color(red: 0.08, green: 0.45, blue: 0.52),
        Color(red: 0.34, green: 0.34, blue: 0.68),
        Color(red: 0.55, green: 0.31, blue: 0.17),
        Color(red: 0.72, green: 0.24, blue: 0.44),
        Color(red: 0.58, green: 0.22, blue: 0.58),
    ]

    /// The same hues lifted for the dark history background.
    private static let darkPalette: [Color] = [
        Color(red: 0.45, green: 0.65, blue: 1.00),
        Color(red: 0.35, green: 0.85, blue: 0.60),
        Color(red: 1.00, green: 0.70, blue: 0.35),
        Color(red: 0.75, green: 0.60, blue: 1.00),
        Color(red: 1.00, green: 0.45, blue: 0.55),
        Color(red: 0.35, green: 0.85, blue: 0.85),
        Color(red: 0.60, green: 0.60, blue: 1.00),
        Color(red: 0.85, green: 0.65, blue: 0.45),
        Color(red: 1.00, green: 0.50, blue: 0.75),
        Color(red: 0.85, green: 0.55, blue: 0.95),
    ]

    static let paletteCount = palette.count

    static func key(_ identity: String) -> String {
        identity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func index(for key: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return Int(hash % UInt64(palette.count))
    }

    static func color(at index: Int, dark: Bool = false) -> Color {
        let colors = dark ? darkPalette : palette
        return colors[index % colors.count]
    }

    static func color(for identity: String, dark: Bool = false) -> Color {
        color(at: index(for: key(identity)), dark: dark)
    }
}

// MARK: - Graph gutter

/// One row of the commit graph, drawn from the ports described by
/// `CommitGraphRow`. Edges between two lanes are stroked with a vertical
/// gradient from the incoming lane colour to the outgoing lane colour, which is
/// how Nimble blends e.g. a red node into the blue merge lane.
private struct CommitGraphGutter: View {
    let row: CommitGraphRow
    let width: CGFloat
    let height: CGFloat
    /// The layout seeds the first commit's lane so its row owns a top port; the
    /// reference UI does not draw a stub above the newest node.
    let isFirstRow: Bool
    /// Nothing is drawn below the oldest row: the layout keeps stale bottom
    /// ports for lanes that converged into a parentless commit.
    let isLastRow: Bool

    private static let laneWidth: CGFloat = 16
    private static let padding: CGFloat = 9
    private static let nodeRadius: CGFloat = 4.0
    private static let strokeStyle = StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round)

    var body: some View {
        Canvas { context, size in
            draw(into: &context, size: size)
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }

    // MARK: Coordinates

    /// Horizontal centre of a lane column, in gutter-local coordinates.
    private static func laneX(_ lane: Int) -> CGFloat {
        padding + laneWidth / 2 + laneWidth * CGFloat(lane)
    }

    private static func color(_ index: Int) -> Color {
        KnotTheme.Colors.nimbleGraphColor(index)
    }

    // MARK: Drawing

    private func draw(into context: inout GraphicsContext, size: CGSize) {
        let height = max(size.height, 1)
        let midY = height / 2
        let nodeX = Self.laneX(row.lane)
        let nodeColor = Self.color(row.colorIndex)
        let style = Self.strokeStyle

        // Bottom ports already continued by a top port, so they are not drawn a
        // second time as a branch leaving the node.
        var continuedBottomLanes: Set<Int> = []

        // 1. Top edge. The node lane stops at the node, converging lanes bend
        //    into it, and every other lane passes through (bending if the
        //    layout compacted it to a new column).
        for (lane, colorIndex) in row.topLanes.sorted(by: { $0.key < $1.key }) {
            let laneColor = Self.color(colorIndex)
            if lane == row.lane {
                if isFirstRow { continue }
                Self.stroke(
                    Self.line(from: CGPoint(x: nodeX, y: 0), to: CGPoint(x: nodeX, y: midY)),
                    from: nodeColor, to: nodeColor, y0: 0, y1: midY,
                    style: style, context: &context
                )
            } else if row.incomingLanes.contains(lane) {
                let startX = Self.laneX(lane)
                let endX = nodeX + (startX < nodeX ? -Self.nodeRadius : Self.nodeRadius)
                Self.stroke(
                    Self.incomingCurve(
                        from: CGPoint(x: startX, y: 0),
                        to: CGPoint(x: endX, y: midY)
                    ),
                   from: laneColor, to: nodeColor, y0: 0, y1: midY,
                    style: style, context: &context
                )
            } else {
                let target = Self.matchingBottomLane(
                    for: lane,
                    colorIndex: colorIndex,
                    row: row,
                    used: continuedBottomLanes
                )
                if let target {
                    continuedBottomLanes.insert(target)
                    let endX = Self.laneX(target)
                    let endColor = Self.color(row.bottomLanes[target] ?? colorIndex)
                    if target == lane {
                        Self.stroke(
                            Self.line(from: CGPoint(x: endX, y: 0), to: CGPoint(x: endX, y: height)),
                            from: laneColor, to: endColor, y0: 0, y1: height,
                            style: style, context: &context
                        )
                    } else {
                        Self.stroke(
                            Self.curve(from: CGPoint(x: Self.laneX(lane), y: 0), to: CGPoint(x: endX, y: height)),
                            from: laneColor, to: endColor, y0: 0, y1: height,
                            style: style, context: &context
                        )
                    }
                } else {
                    Self.stroke(
                        Self.line(
                            from: CGPoint(x: Self.laneX(lane), y: 0),
                            to: CGPoint(x: Self.laneX(lane), y: height)
                        ),
                        from: laneColor, to: laneColor, y0: 0, y1: height,
                        style: style, context: &context
                    )
                }
            }
        }

        // 2. Bottom edge ports that no top port continues: the node's lane
        //    heading to its first parent plus the extra lanes a merge opens.
        //    The last row has nothing below it, so its bottom ports are dropped.
        for (lane, colorIndex) in (isLastRow ? [:] : row.bottomLanes).sorted(by: { $0.key < $1.key }) {
            guard !continuedBottomLanes.contains(lane) else { continue }
            let laneColor = Self.color(colorIndex)
            if lane == row.lane {
                // A parentless commit ends its line at the node; the layout still
                // owns a bottom port so the row closes, but nothing is drawn.
                guard !row.commit.parents.isEmpty else { continue }
                Self.stroke(
                    Self.line(from: CGPoint(x: nodeX, y: midY), to: CGPoint(x: nodeX, y: height)),
                    from: nodeColor, to: nodeColor, y0: midY, y1: height,
                    style: style, context: &context
                )
            } else {
                let targetX = Self.laneX(lane)
                let startX = nodeX + (targetX >= nodeX ? Self.nodeRadius : -Self.nodeRadius)
                Self.stroke(
                    Self.outgoingCurve(
                        from: CGPoint(x: startX, y: midY),
                        to: CGPoint(x: targetX, y: height)
                    ),
                    from: nodeColor, to: laneColor, y0: midY, y1: height,
                    style: style, context: &context
                )
            }
        }

        // 3. Nodes last so the dot sits on top of its lines. Nimble draws every
        //    node as a solid disc, merge commits included.
        let nodeRect = CGRect(
            x: nodeX - Self.nodeRadius,
            y: midY - Self.nodeRadius,
            width: Self.nodeRadius * 2,
            height: Self.nodeRadius * 2
        )
        context.fill(Path(ellipseIn: nodeRect), with: .color(nodeColor))
    }

    /// Finds the bottom port that continues a pass-through lane entering from
    /// the top edge. Usually it is the same column; after lane compaction the
    /// lane may have shifted left and is identified by its stable colour.
    private static func matchingBottomLane(
        for lane: Int,
        colorIndex: Int,
        row: CommitGraphRow,
        used: Set<Int>
    ) -> Int? {
        if lane != row.lane,
           let sameColumn = row.bottomLanes[lane],
           sameColumn == colorIndex,
           !used.contains(lane) {
            return lane
        }
        let candidates = row.bottomLanes
            .filter { $0.value == colorIndex && $0.key != row.lane && !used.contains($0.key) }
            .map(\.key)
        return candidates.min { abs($0 - lane) < abs($1 - lane) }
    }

    // MARK: Paths

    private static func line(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        return path
    }

    /// Branch leaving a commit node: leaves the dot's side horizontally,
    /// turns down through a rounded quarter-corner, then runs straight into
    /// the destination lane. This is the orthogonal routing Nimble uses for
    /// graph branches: a flat lead-out followed by a soft elbow, not an S-curve.
    private static func outgoingCurve(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        path.move(to: start)
        let dx = end.x - start.x
        let dy = end.y - start.y
        guard abs(dx) > 0.01, abs(dy) > 0.01 else {
            path.addLine(to: end)
            return path
        }

        let direction: CGFloat = dx >= 0 ? 1 : -1
        let radius = min(8.0, abs(dx))
        let cornerStart = CGPoint(x: end.x - direction * radius, y: start.y)
        let cornerEnd = CGPoint(x: end.x, y: start.y + radius)
        let kappa: CGFloat = 0.552_284_75

        path.addLine(to: cornerStart)
        path.addCurve(
            to: cornerEnd,
            control1: CGPoint(x: cornerStart.x + direction * radius * kappa, y: cornerStart.y),
            control2: CGPoint(x: cornerEnd.x, y: cornerEnd.y - radius * kappa)
        )
        path.addLine(to: end)
        return path
    }

    /// A lane converging into a commit: comes straight down the lane, turns
    /// through a rounded quarter-corner, then joins the dot horizontally.
    private static func incomingCurve(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        path.move(to: start)
        let dx = end.x - start.x
        let dy = end.y - start.y
        guard abs(dx) > 0.01, abs(dy) > 0.01 else {
            path.addLine(to: end)
            return path
        }

        let direction: CGFloat = dx >= 0 ? 1 : -1
        let radius = min(8.0, abs(dx))
        let cornerStart = CGPoint(x: start.x, y: end.y - radius)
        let cornerEnd = CGPoint(x: start.x + direction * radius, y: end.y)
        let kappa: CGFloat = 0.552_284_75

        path.addLine(to: cornerStart)
        path.addCurve(
            to: cornerEnd,
            control1: CGPoint(x: cornerStart.x, y: cornerStart.y + radius * kappa),
            control2: CGPoint(x: cornerEnd.x - direction * radius * kappa, y: cornerEnd.y)
        )
        path.addLine(to: end)
        return path
    }

    /// Smooth cubic between two edge ports; leaves and enters vertically so
    /// bends look like flowing lanes instead of diagonals. The controls sit
    /// late/early so the middle never flattens into a horizontal shelf.
    private static func curve(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        path.move(to: start)
        let deltaY = end.y - start.y
        path.addCurve(
            to: end,
            control1: CGPoint(x: start.x, y: start.y + deltaY * 0.75),
            control2: CGPoint(x: end.x, y: end.y - deltaY * 0.75)
        )
        return path
    }

    /// Strokes a path with a vertical colour ramp: the edge keeps the incoming
    /// lane's colour at `y0` and fades into the target colour at `y1`.
    private static func stroke(
        _ path: Path,
        from: Color,
        to: Color,
        y0: CGFloat,
        y1: CGFloat,
        style: StrokeStyle,
        context: inout GraphicsContext
    ) {
        let shading = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [from, to]),
            startPoint: CGPoint(x: 0, y: y0),
            endPoint: CGPoint(x: 0, y: max(y1, y0 + 0.5))
        )
        context.stroke(path, with: shading, style: style)
    }
}

// MARK: - Date formatting

/// Formats commit dates the way Nimble does:
///
/// * `Today, 9:47`
/// * `Yesterday, 19:45`
/// * `Nov 27 at 15:15`
/// * `Nov 27, 2024 at 15:15` for dates from another year
///
/// The month name and relative words follow the app language; the clock stays
/// 24-hour to match the compact Nimble reference layout.
struct RelativeCommitDateFormatter {
    private let calendar: Calendar
    private let time: DateFormatter
    private let monthDay: DateFormatter
    private let monthDayYear: DateFormatter
    private let cache: NSCache<NSString, NSString>

    init(calendar: Calendar = .autoupdatingCurrent) {
        self.calendar = calendar

        let locale = L10n.current.locale
        func formatter(_ format: String) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.dateFormat = format
            return formatter
        }
        time = formatter("H:mm")
        monthDay = formatter("MMM d")
        monthDayYear = formatter("MMM d, yyyy")
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 20_000
        self.cache = cache
    }

    func string(for date: Date, relativeTo now: Date = Date()) -> String {
        let dayKey = calendar.startOfDay(for: now).timeIntervalSince1970
        let cacheKey = "\(date.timeIntervalSince1970)|\(dayKey)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached as String
        }
        let clock = time.string(from: date)
        let result: String
        if calendar.isDate(date, inSameDayAs: now) {
            result = L10n.tFormat("Today, %@", clock)
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                  calendar.isDate(date, inSameDayAs: yesterday) {
            result = L10n.tFormat("Yesterday, %@", clock)
        } else {
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            let day = sameYear ? monthDay.string(from: date) : monthDayYear.string(from: date)
            result = L10n.tFormat("%@ at %@", day, clock)
        }
        cache.setObject(result as NSString, forKey: cacheKey)
        return result
    }
}
