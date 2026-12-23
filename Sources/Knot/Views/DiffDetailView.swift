import AppKit
import DesignSystem
import GitKit
import SwiftUI

// MARK: - Diff detail

/// Right-hand pane of the Changes mode on Nimble's #FAFAFA background.
/// Shows the selected file diff (unified or side by side) or an empty state.
struct DiffDetailView: View {
    @ObservedObject var model: RepoViewModel

    var body: some View {
        Group {
            if let file = model.selectedDiff {
                let isConflict = model.selectedDiffIsConflict
                FileDiffView(
                    model: model,
                    file: file,
                    showsHunkActions: !isConflict,
                    forceSideBySide: isConflict,
                    showsConflictLabels: isConflict,
                    markdownSource: isConflict ? nil : previewSource(for: file),
                    presentationKey: model.diffPresentationKey
                )
            } else {
                ContentUnavailableView(
                    "No file selected",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Select a change on the left to view its diff.")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(KnotTheme.Colors.nimbleBackground)
    }

    /// Working-tree changes preview the file on disk; staged changes preview
    /// the staged blob in the index so both panes match what they describe.
    private func previewSource(for file: FileDiff) -> FileContentSource? {
        let path = file.newPath.isEmpty ? file.oldPath : file.newPath
        guard !path.isEmpty else { return nil }
        if file.kind == .untracked { return .workingTree }
        return model.selectedDiffIsStaged ? .index : .workingTree
    }
}

// MARK: - File diff

struct FileDiffView: View {
    @ObservedObject var model: RepoViewModel
    let file: FileDiff
    /// Commit details in the History drawer are read-only: hide the staging
    /// and discarding controls that belong to the working-tree Changes pane.
    var showsHunkActions: Bool = true
    /// Unresolved conflicts always compare the two index stages left/right
    /// with only differing lines, regardless of the global diff layout.
    var forceSideBySide: Bool = false
    /// Overrides the global diff layout for read-only previews that carry
    /// their own layout picker (for example the merge code-review sheet).
    var layoutOverride: RepoViewModel.DiffLayout? = nil
    /// Show explicit left/right captions above a conflict comparison.
    var showsConflictLabels: Bool = false
    /// Snapshot to read for the Markdown preview. Nil disables the preview
    /// toggle (for example a call site that has no file backing).
    var markdownSource: FileContentSource? = nil
    /// Changes whenever the diff content may have changed (file load version or
    /// commit OID). Never use the path-only `FileDiff.id` as the cache key.
    var presentationKey: String = ""
    @AppStorage("settings.syntaxHighlighting") private var syntaxHighlighting = true
    @AppStorage(MarkdownPreviewWidth.settingKey) private var markdownPreviewWidthRaw =
        MarkdownPreviewWidth.defaultWidth.rawValue

    @State private var hunkToDiscard: DiffHunk?
    @State private var viewMode: FileViewMode = .diff
    @State private var presentation: DiffPresentation?
    @State private var presentationKeyValue: String?
    @State private var horizontalPanOffset: CGFloat = 0

    private enum FileViewMode: Hashable {
        case diff
        case preview
    }

    private var isUntracked: Bool { file.kind == .untracked }

    private var previewPath: String {
        file.newPath.isEmpty ? file.oldPath : file.newPath
    }

    private var isMarkdownFile: Bool {
        let ext = (previewPath as NSString).pathExtension.lowercased()
        return ["md", "markdown", "mdown", "mkd"].contains(ext)
    }

    private var canPreviewMarkdown: Bool {
        isMarkdownFile && markdownSource != nil && !previewPath.isEmpty
    }

    private var language: SyntaxLanguage {
        SyntaxLanguage(pathExtension: (file.displayPath as NSString).pathExtension)
    }

    var body: some View {
        let key = presentationKey.isEmpty
            ? "\(file.id)|\(file.hunks.count)|\(file.additions)|\(file.removals)"
            : presentationKey
        let cached = presentationKeyValue == key
            ? presentation
            : DiffPresentationStore.cached(forKey: key)
        let isLoadingLarge = presentationKeyValue == key && presentation == nil
        let small = cached == nil
            && !isLoadingLarge
            && DiffPresentation.lineCount(of: file) <= 1200
        let active = cached ?? (small ? DiffPresentation(file: file) : nil)
        VStack(spacing: 0) {
            if canPreviewMarkdown {
                markdownToolbar
            }
            if file.isTruncated {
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
                .background(KnotTheme.Colors.nimbleGroupOrange.opacity(0.10))
            }
            content(presentation: active)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .task(id: key) {
            if let cached = DiffPresentationStore.cached(forKey: key) {
                presentation = cached
                presentationKeyValue = key
                return
            }
            if small {
                let built = DiffPresentation(file: file)
                DiffPresentationStore.store(built, forKey: key)
                presentation = built
                presentationKeyValue = key
                return
            }
            presentation = nil
            presentationKeyValue = key
            let worker = Task.detached(priority: .userInitiated) {
                DiffPresentation(file: file)
            }
            let built = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            DiffPresentationStore.store(built, forKey: key)
            presentation = built
            presentationKeyValue = key
        }
        .onChange(of: file.id) { _, _ in
            viewMode = .diff
            horizontalPanOffset = 0
        }
        .onChange(of: key) { _, _ in horizontalPanOffset = 0 }
        .onChange(of: model.diffLayout) { _, _ in horizontalPanOffset = 0 }
        .onChange(of: markdownSource) { _, _ in viewMode = .diff }
        .onChange(of: model.repositoryURL) { _, _ in
            presentation = nil
            presentationKeyValue = nil
            hunkToDiscard = nil
            viewMode = .diff
            horizontalPanOffset = 0
        }
        .confirmationDialog(
            Text(L10n.t("放弃此代码块？")),
            isPresented: Binding(
                get: { hunkToDiscard != nil },
                set: { if !$0 { hunkToDiscard = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Discard", role: .destructive) {
                if let hunk = hunkToDiscard {
                    hunkToDiscard = nil
                    Task { await model.discard(hunk: hunk, in: file) }
                }
            }
            Button("Cancel", role: .cancel) { hunkToDiscard = nil }
        } message: {
            Text("The working tree changes in this chunk will be deleted.")
        }
    }

    // MARK: Markdown preview toolbar

    private var markdownPreviewWidth: MarkdownPreviewWidth {
        MarkdownPreviewWidth(rawValue: markdownPreviewWidthRaw) ?? MarkdownPreviewWidth.defaultWidth
    }

    private var markdownPreviewWidthSelection: Binding<MarkdownPreviewWidth> {
        Binding(
            get: { markdownPreviewWidth },
            set: { markdownPreviewWidthRaw = $0.rawValue }
        )
    }

    private var markdownToolbar: some View {
        HStack(spacing: 8) {
            if viewMode == .preview {
                KnotSegmentedControl(
                    options: MarkdownPreviewWidth.allCases.map { option in
                        KnotSegmentedOption(
                            value: option,
                            title: option.title,
                            help: option.title
                        )
                    },
                    selection: markdownPreviewWidthSelection,
                    fontSize: 10.5,
                    horizontalPadding: 8
                )
                .help(Text(L10n.t("Markdown 预览页宽")))
            }
            Spacer(minLength: 0)
            KnotSegmentedControl(
                options: [
                    KnotSegmentedOption(
                        value: FileViewMode.diff,
                        title: L10n.t("Diff"),
                        help: L10n.t("Diff")
                    ),
                    KnotSegmentedOption(
                        value: FileViewMode.preview,
                        title: L10n.t("Preview"),
                        help: L10n.t("Preview")
                    )
                ],
                selection: $viewMode
            )
            .help(Text(L10n.t("切换 Diff 与 Markdown 预览")))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(KnotTheme.Colors.nimbleBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)
        }
    }

    // MARK: Content

    @ViewBuilder
    private func content(presentation: DiffPresentation?) -> some View {
        if viewMode == .preview, canPreviewMarkdown, let source = markdownSource {
            MarkdownPreviewView(
                model: model,
                path: previewPath,
                source: source,
                version: model.selectedDiffVersion,
                pageWidth: markdownPreviewWidth
            )
        } else if file.kind == .binary {
            unavailable(
                "二进制文件",
                systemImage: "doc.zipper",
                description: Text(verbatim: file.notice ?? L10n.t("该文件没有可显示的文本差异。"))
            )
        } else if file.hunks.isEmpty {
            unavailable(
                "没有差异",
                systemImage: "equal.circle",
                description: Text(verbatim: file.notice ?? L10n.t("文件与仓库版本一致。"))
            )
        } else if let presentation {
            if forceSideBySide || (layoutOverride ?? model.diffLayout) == .sideBySide {
                sideBySideContent(presentation)
            } else {
                unifiedContent(presentation)
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func unavailable(
        _ title: LocalizedStringKey,
        systemImage: String,
        description: Text
    ) -> some View {
        ContentUnavailableView(title, systemImage: systemImage, description: description)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Unified layout

    private func unifiedContent(_ presentation: DiffPresentation) -> some View {
        GeometryReader { proxy in
            let contentWidth = max(proxy.size.width, presentation.unifiedWidth)
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(presentation.unifiedItems) { item in
                        switch item {
                        case .header(let hunk, let index):
                            chunkHeader(hunk, index: index)
                                .padding(.top, index == 0 ? 22 : 14)
                        case .line(let row):
                            UnifiedDiffLineRow(line: row.line, language: language)
                        }
                    }
                }
                .padding(.bottom, 16)
                .frame(width: contentWidth, alignment: .leading)
                .frame(minHeight: proxy.size.height, alignment: .topLeading)
            }
        }
    }

    // MARK: Side-by-side layout

    private func sideBySideContent(_ presentation: DiffPresentation) -> some View {
        GeometryReader { proxy in
            // 两列始终各占当前视口一半并固定中间分割线；超长行只在各自半栏内
            // 同步横向平移（行号与标记固定），不再把整组左右列一起撑宽滚动。
            let columnWidth = max((proxy.size.width - 1) / 2, 150)
            let sideWidths = presentation.sideWidths
            let maxPan = max(
                0,
                max(sideWidths.old, sideWidths.new).rounded(.up) - columnWidth
            )
            let showsHorizontalBar = maxPan > 0.5
            let barHeight: CGFloat = showsHorizontalBar ? HorizontalDiffScrollBar.height : 0
            let appliedPan = min(max(horizontalPanOffset, 0), maxPan)
            VStack(spacing: 0) {
                if showsConflictLabels {
                    conflictLabels
                }
                ScrollView(.vertical) {
                    // One flat lazy list instead of a VStack per hunk. A large
                    // hunk now only creates the rows near the viewport.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(presentation.sideBySideItems) { item in
                            switch item {
                            case .header(let hunk, let index):
                                chunkHeader(hunk, index: index)
                                    .padding(.top, index == 0 ? 22 : 14)
                            case .row(let row):
                                HStack(spacing: 0) {
                                    SideBySideCell(
                                        line: row.left,
                                        side: .old,
                                        width: columnWidth,
                                        language: language,
                                        horizontalOffset: appliedPan
                                    )
                                    Rectangle()
                                        .fill(KnotTheme.Colors.nimbleDivider)
                                        .frame(width: 1)
                                    SideBySideCell(
                                        line: row.right,
                                        side: .new,
                                        width: columnWidth,
                                        language: language,
                                        horizontalOffset: appliedPan
                                    )
                                }
                                .frame(height: 22)
                            }
                        }
                    }
                    .padding(.bottom, 16)
                    .frame(width: columnWidth * 2 + 1, alignment: .leading)
                    .frame(
                        minHeight: max(
                            proxy.size.height
                                - (showsConflictLabels ? 26 : 0)
                                - barHeight,
                            0
                        ),
                        alignment: .top
                    )
                }
                .background(
                    HorizontalDiffScrollMonitor(
                        maxOffset: maxPan,
                        panOffset: $horizontalPanOffset
                    )
                )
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

    /// Explicit column captions for conflict comparisons. Left is index stage 2
    /// (ours / current checked-out side), right is stage 3 (theirs / incoming).
    private var conflictLabels: some View {
        HStack(spacing: 0) {
            Text(L10n.t("当前分支版本（Ours）"))
                .font(KnotTheme.Fonts.smallSemibold)
                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12)
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(width: 1)
            Text(L10n.t("传入分支版本（Theirs）"))
                .font(KnotTheme.Fonts.smallSemibold)
                .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12)
        }
        .frame(height: 26)
        .background(KnotTheme.Colors.nimbleBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)
        }
    }

    // MARK: Chunk header

    private func chunkHeader(_ hunk: DiffHunk, index: Int) -> some View {
        // Deleted files have no new-side lines; show the old range instead of
        // the meaningless "Lines 0 - 0" that a new-side-only header produces.
        let start = hunk.newCount == 0 ? hunk.oldStart : hunk.newStart
        let count = hunk.newCount == 0 ? hunk.oldCount : hunk.newCount
        let offset = min(max(count - 1, 0), 1_000_000_000)
        let (rawEnd, overflow) = start.addingReportingOverflow(offset)
        let endText = overflow ? "\(start)" : "\(rawEnd)"
        return HunkHeaderView(
            title: L10n.tFormat("Chunk %d: Lines %d - %@", index + 1, start, endText),
            isStaged: model.selectedDiffIsStaged,
            showsActions: showsHunkActions && !isUntracked,
            onStage: { Task { await model.stage(hunk: hunk, in: file) } },
            onUnstage: { Task { await model.unstage(hunk: hunk, in: file) } },
            onDiscard: { hunkToDiscard = hunk }
        )
    }
}

// MARK: - Chunk header

private struct HunkHeaderView: View {
    let title: String
    let isStaged: Bool
    let showsActions: Bool
    let onStage: () -> Void
    let onUnstage: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text(verbatim: title)
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                .lineLimit(1)

            Spacer(minLength: 8)

            if showsActions {
                if isStaged {
                    HunkActionButton(title: L10n.t("Unstage chunk"), action: onUnstage)
                } else {
                    HunkActionButton(title: L10n.t("Stage chunk"), action: onStage)
                    HunkActionButton(title: L10n.t("Discard chunk"), action: onDiscard)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 6)
    }
}

private struct HunkActionButton: View {
    let title: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(isHovered ? KnotTheme.Colors.nimbleModified : KnotTheme.Colors.nimbleTextTertiary)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .knotHoverAnimation(isHovered)
    }
}

// MARK: - Line layout metrics

private enum DiffMetrics {
    /// Width of each of the two old/new line-number columns.
    static let lineNumberWidth: CGFloat = 30
    /// Width of the `+` / `-` gutter.
    static let markerWidth: CGFloat = 12
    /// Gap between the line-number gutter and the marker column.
    static let markerGap: CGFloat = 18
    /// Gap between the marker and the code text.
    static let textGap: CGFloat = 6
    /// Height of one diff line.
    static let rowHeight: CGFloat = 17
    /// Horizontal inset of a row's tinted background inside the pane.
    static let highlightInset: CGFloat = 16
}

// MARK: - Unified rows

struct UnifiedDiffLineRow: View {
    let line: DiffLine
    let language: SyntaxLanguage
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("settings.syntaxHighlighting") private var syntaxHighlighting = true

    var body: some View {
        HStack(spacing: 0) {
            lineNumber(line.oldLineNumber)
            lineNumber(line.newLineNumber)

            Text(DiffLineStyle.marker(for: line))
                .font(KnotTheme.Fonts.calloutMono)
                .foregroundStyle(DiffLineStyle.markerColor(for: line))
                .frame(width: DiffMetrics.markerWidth)
                .padding(.leading, DiffMetrics.markerGap)

            Text(SyntaxHighlighter.highlighted(
                DiffLineStyle.displayText(for: line),
                language: language,
                enabled: syntaxHighlighting,
                appearance: colorScheme == .dark ? "dark" : "light"
            ))
                .font(KnotTheme.Fonts.bodyLargeMono)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.leading, DiffMetrics.textGap)

            Spacer(minLength: 0)
        }
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: DiffMetrics.rowHeight)
        .background {
            if let tint = DiffLineStyle.highlightColor(for: line) {
                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    .fill(tint)
                    .padding(.horizontal, DiffMetrics.highlightInset)
            }
        }
    }

    private func lineNumber(_ number: Int?) -> some View {
        Text(number.map(String.init) ?? "")
            .font(KnotTheme.Fonts.bodyMono)
            .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
            .frame(width: DiffMetrics.lineNumberWidth, alignment: .trailing)
    }
}

// MARK: - Side-by-side rows

struct SideBySideCell: View {
    enum Side {
        case old
        case new
    }

    let line: DiffLine?
    let side: Side
    let width: CGFloat
    let language: SyntaxLanguage
    /// Shared horizontal scroll offset applied to the code text only; the
    /// line-number gutter and marker stay fixed while both columns pan together.
    var horizontalOffset: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("settings.syntaxHighlighting") private var syntaxHighlighting = true

    /// Total fixed horizontal chrome around the code text: outer cell padding,
    /// line-number gutter, marker gutter and leading text gap.
    static let horizontalChromeWidth: CGFloat = 24 + 30 + 12 + 6 + 6

    private var codeWidth: CGFloat {
        max(self.width - Self.horizontalChromeWidth, 1)
    }

    var body: some View {
        Group {
            if let line {
                HStack(spacing: 0) {
                    Text(numberText(for: line))
                        .font(KnotTheme.Fonts.bodyMono)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                        .frame(width: DiffMetrics.lineNumberWidth, alignment: .trailing)

                    Text(DiffLineStyle.marker(for: line))
                        .font(KnotTheme.Fonts.calloutMono)
                        .foregroundStyle(DiffLineStyle.markerColor(for: line))
                        .frame(width: DiffMetrics.markerWidth)
                        .padding(.leading, 6)

                    Text(SyntaxHighlighter.highlighted(
                        DiffLineStyle.displayText(for: line),
                        language: language,
                        enabled: syntaxHighlighting,
                        appearance: colorScheme == .dark ? "dark" : "light"
                    ))
                        .font(KnotTheme.Fonts.bodyLargeMono)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .offset(x: -max(horizontalOffset, 0))
                        .frame(width: codeWidth, alignment: .leading)
                        .clipped()
                        .padding(.leading, DiffMetrics.textGap)
                }
            } else {
                Color.clear
            }
        }
        .padding(.horizontal, 12)
        .frame(width: width, height: DiffMetrics.rowHeight, alignment: .leading)
        .background {
            if let line, let tint = DiffLineStyle.highlightColor(for: line) {
                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    .fill(tint)
                    .padding(.horizontal, 4)
            }
        }
        .clipped()
    }

    private func numberText(for line: DiffLine) -> String {
        let number = side == .old ? line.oldLineNumber : line.newLineNumber
        return number.map(String.init) ?? ""
    }
}

// MARK: - Line styling

private enum DiffLineStyle {
    static func marker(for line: DiffLine) -> String {
        switch line.kind {
        case .context: return ""
        case .addition: return "+"
        case .deletion: return "-"
        }
    }

    static func markerColor(for line: DiffLine) -> Color {
        switch line.kind {
        case .context: return .clear
        case .addition: return KnotTheme.Colors.nimblePositive
        case .deletion: return KnotTheme.Colors.nimbleNegative
        }
    }

    static func highlightColor(for line: DiffLine) -> Color? {
        switch line.kind {
        case .context: return nil
        case .addition: return KnotTheme.Colors.nimbleAdditionHighlight
        case .deletion: return KnotTheme.Colors.nimbleDeletionHighlight
        }
    }

    static func displayText(for line: DiffLine) -> String {
        line.text.isEmpty ? " " : line.text
    }
}
