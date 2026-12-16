import AppKit
import DesignSystem
import GitKit
import SwiftUI

// MARK: - Palette

/// Nimble 0.0.49 light palette for the diff pane. File-local copy of the
/// Changes-mode tokens so the pane stays self-contained.
private enum NimblePalette {
    static let background = KnotTheme.Colors.nimbleBackground
    static let accent = KnotTheme.Colors.nimbleModified
    static let positive = KnotTheme.Colors.nimblePositive
    static let negative = KnotTheme.Colors.nimbleNegative
    static let textPrimary = KnotTheme.Colors.nimbleTextPrimary
    static let textSecondary = KnotTheme.Colors.nimbleTextSecondary
    static let textTertiary = KnotTheme.Colors.nimbleTextTertiary
    static let divider = KnotTheme.Colors.nimbleDivider
    static let additionHighlight = KnotTheme.Colors.nimbleAdditionHighlight
    static let deletionHighlight = KnotTheme.Colors.nimbleDeletionHighlight
    static let badgeFill = KnotTheme.Colors.nimbleListHighlight
}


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
                    markdownSource: isConflict ? nil : previewSource(for: file)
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
        .background(NimblePalette.background)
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
    /// Show explicit left/right captions above a conflict comparison.
    var showsConflictLabels: Bool = false
    /// Snapshot to read for the Markdown preview. Nil disables the preview
    /// toggle (for example a call site that has no file backing).
    var markdownSource: FileContentSource? = nil
    @AppStorage("settings.syntaxHighlighting") private var syntaxHighlighting = true

    @State private var hunkToDiscard: DiffHunk?
    @State private var viewMode: FileViewMode = .diff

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
        VStack(spacing: 0) {
            if canPreviewMarkdown {
                markdownToolbar
            }
            if file.isTruncated {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                    Text(L10n.t("Diff 过大，仅显示前一部分内容"))
                        .font(.system(size: 11, weight: .medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(KnotTheme.Colors.nimbleGroupOrange.opacity(0.10))
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onChange(of: file.id) { _, _ in viewMode = .diff }
        .onChange(of: markdownSource) { _, _ in viewMode = .diff }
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

    private var markdownToolbar: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Picker("", selection: $viewMode) {
                Text(L10n.t("Diff")).tag(FileViewMode.diff)
                Text(L10n.t("Preview")).tag(FileViewMode.preview)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 150)
            .help(Text(L10n.t("切换 Diff 与 Markdown 预览")))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(NimblePalette.background)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(NimblePalette.divider)
                .frame(height: 1)
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if viewMode == .preview, canPreviewMarkdown, let source = markdownSource {
            MarkdownPreviewView(
                model: model,
                path: previewPath,
                source: source,
                refreshToken: model.snapshot.loadedAt
            )
        } else if file.kind == .binary {
            unavailable(
                "Binary file",
                systemImage: "doc.zipper",
                description: file.notice ?? "No text diff is available for this file."
            )
        } else if file.hunks.isEmpty {
            unavailable(
                "No differences",
                systemImage: "equal.circle",
                description: file.notice ?? "The file matches the repository version."
            )
        } else if forceSideBySide || model.diffLayout == .sideBySide {
            sideBySideContent
        } else {
            unifiedContent
        }
    }

    private func unavailable(_ title: String, systemImage: String, description: String) -> some View {
        ContentUnavailableView(title, systemImage: systemImage, description: Text(description))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Unified layout

    private var unifiedContent: some View {
        GeometryReader { proxy in
            let contentWidth = max(proxy.size.width, estimatedUnifiedWidth)
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(file.hunks.indices, id: \.self) { index in
                        let hunk = file.hunks[index]
                        VStack(alignment: .leading, spacing: 0) {
                            chunkHeader(hunk, index: index)
                            ForEach(hunk.lines.indices, id: \.self) { lineIndex in
                                UnifiedDiffLineRow(line: hunk.lines[lineIndex], language: language)
                            }
                        }
                        .padding(.top, index == 0 ? 22 : 14)
                    }
                }
                .padding(.bottom, 16)
                .frame(width: contentWidth, alignment: .leading)
                .frame(minHeight: proxy.size.height, alignment: .topLeading)
            }
        }
    }

    // MARK: Side-by-side layout

    private var sideBySideContent: some View {
        GeometryReader { proxy in
            // Leave room for the 1pt gutter between the two columns so the
            // columns never overflow the pane (which would add a scrollbar).
            let minimumColumn = max((proxy.size.width - 1) / 2, 150)
            let sideWidths = estimatedSideWidths
            let columnWidth = max(minimumColumn, sideWidths.old, sideWidths.new)
            let contentWidth = columnWidth * 2 + 1
            VStack(spacing: 0) {
                if showsConflictLabels {
                    conflictLabels
                }
                ScrollView([.vertical, .horizontal]) {
                    // One flat lazy list instead of a VStack per hunk. A large
                    // hunk now only creates the rows near the viewport.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(sideBySideItems) { item in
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
                                        language: language
                                    )
                                    Rectangle()
                                        .fill(NimblePalette.divider)
                                        .frame(width: 1)
                                    SideBySideCell(
                                        line: row.right,
                                        side: .new,
                                        width: columnWidth,
                                        language: language
                                    )
                                }
                                .frame(height: 22)
                            }
                        }
                    }
                    .padding(.bottom, 16)
                    .frame(width: max(contentWidth, proxy.size.width), alignment: .leading)
                    .frame(
                        minHeight: max(proxy.size.height - (showsConflictLabels ? 26 : 0), 0),
                        alignment: .top
                    )
                }
            }
        }
    }

    /// Explicit column captions for conflict comparisons. Left is index stage 2
    /// (ours / current checked-out side), right is stage 3 (theirs / incoming).
    private var conflictLabels: some View {
        HStack(spacing: 0) {
            Text(L10n.t("当前分支版本（Ours）"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(NimblePalette.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12)
            Rectangle()
                .fill(NimblePalette.divider)
                .frame(width: 1)
            Text(L10n.t("传入分支版本（Theirs）"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(NimblePalette.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12)
        }
        .frame(height: 26)
        .background(NimblePalette.background)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(NimblePalette.divider)
                .frame(height: 1)
        }
    }

    private enum SideBySideItem: Identifiable {
        case header(DiffHunk, Int)
        case row(AlignedDiffRow)

        var id: String {
            switch self {
            case .header(let hunk, let index):
                return "h-\(index)-\(hunk.id)"
            case .row(let row):
                return "r-\(row.id)"
            }
        }
    }

    private var sideBySideItems: [SideBySideItem] {
        var items: [SideBySideItem] = []
        for (index, hunk) in file.hunks.enumerated() {
            items.append(.header(hunk, index))
            items.append(contentsOf: Self.alignedRows(for: hunk).map(SideBySideItem.row))
        }
        return items
    }

    // MARK: Chunk header

    private func chunkHeader(_ hunk: DiffHunk, index: Int) -> some View {
        // Deleted files have no new-side lines; show the old range instead of
        // the meaningless "Lines 0 - 0" that a new-side-only header produces.
        let start = hunk.newCount == 0 ? hunk.oldStart : hunk.newStart
        let count = hunk.newCount == 0 ? hunk.oldCount : hunk.newCount
        let end = start + max(count - 1, 0)
        return HunkHeaderView(
            title: "Chunk \(index + 1): Lines \(start) - \(end)",
            isStaged: model.selectedDiffIsStaged,
            showsActions: showsHunkActions && !isUntracked,
            onStage: { Task { await model.stage(hunk: hunk, in: file) } },
            onUnstage: { Task { await model.unstage(hunk: hunk, in: file) } },
            onDiscard: { hunkToDiscard = hunk }
        )
    }

    // MARK: Width estimation (horizontal scrolling + full-width highlights)

    private var estimatedUnifiedWidth: CGFloat {
        let longest = file.hunks.reduce(0) { partial, hunk in
            max(partial, hunk.lines.reduce(0) { max($0, Self.displayLength(of: $1.text)) })
        }
        // two 30pt line-number columns + 12pt marker + text + horizontal padding
        return 30 * 2 + 12 + CGFloat(longest) * diffMonospacedAdvance + 16 * 2 + 12
    }

    private var estimatedSideWidths: (old: CGFloat, new: CGFloat) {
        var oldLongest = 0
        var newLongest = 0
        for hunk in file.hunks {
            for line in hunk.lines {
                let length = Self.displayLength(of: line.text)
                switch line.kind {
                case .context:
                    oldLongest = max(oldLongest, length)
                    newLongest = max(newLongest, length)
                case .deletion:
                    oldLongest = max(oldLongest, length)
                case .addition:
                    newLongest = max(newLongest, length)
                }
            }
        }
        // one 30pt line-number column + 12pt marker + text + cell padding
        return (
            old: 30 + 12 + CGFloat(oldLongest) * diffMonospacedAdvance + 36,
            new: 30 + 12 + CGFloat(newLongest) * diffMonospacedAdvance + 36
        )
    }

    /// Tabs render wider than a single character; account for that when estimating.
    private static func displayLength(of text: String) -> Int {
        var length = 0
        for character in text {
            length += character == "\t" ? 4 : 1
        }
        return length
    }

    // MARK: Alignment

    /// Pairs each run of deletions with the following run of additions so that a
    /// side-by-side row shows "old on the left, new on the right"; context rows
    /// appear on both sides and unpaired lines leave one side blank.
    private static func alignedRows(for hunk: DiffHunk) -> [AlignedDiffRow] {
        var rows: [AlignedDiffRow] = []
        var nextID = 0
        var index = 0
        let lines = hunk.lines

        while index < lines.count {
            if lines[index].kind == .context {
                rows.append(AlignedDiffRow(id: nextID, left: lines[index], right: lines[index]))
                nextID += 1
                index += 1
                continue
            }

            var deletions: [DiffLine] = []
            var additions: [DiffLine] = []
            while index < lines.count, lines[index].kind == .deletion {
                deletions.append(lines[index])
                index += 1
            }
            while index < lines.count, lines[index].kind == .addition {
                additions.append(lines[index])
                index += 1
            }

            let count = max(deletions.count, additions.count)
            for offset in 0..<count {
                rows.append(
                    AlignedDiffRow(
                        id: nextID,
                        left: offset < deletions.count ? deletions[offset] : nil,
                        right: offset < additions.count ? additions[offset] : nil
                    )
                )
                nextID += 1
            }
        }
        return rows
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
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(NimblePalette.textTertiary)
                .lineLimit(1)

            Spacer(minLength: 8)

            if showsActions {
                if isStaged {
                    HunkActionButton(title: "Unstage chunk", action: onUnstage)
                } else {
                    HunkActionButton(title: "Stage chunk", action: onStage)
                    HunkActionButton(title: "Discard chunk", action: onDiscard)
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
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(isHovered ? NimblePalette.accent : NimblePalette.textTertiary)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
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

private struct UnifiedDiffLineRow: View {
    let line: DiffLine
    let language: SyntaxLanguage
    @AppStorage("settings.syntaxHighlighting") private var syntaxHighlighting = true

    var body: some View {
        HStack(spacing: 0) {
            lineNumber(line.oldLineNumber)
            lineNumber(line.newLineNumber)

            Text(DiffLineStyle.marker(for: line))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(DiffLineStyle.markerColor(for: line))
                .frame(width: DiffMetrics.markerWidth)
                .padding(.leading, DiffMetrics.markerGap)

            Text(SyntaxHighlighter.highlighted(DiffLineStyle.displayText(for: line), language: language, enabled: syntaxHighlighting))
                .font(.system(size: 11.5, design: .monospaced))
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
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(tint)
                    .padding(.horizontal, DiffMetrics.highlightInset)
            }
        }
    }

    private func lineNumber(_ number: Int?) -> some View {
        Text(number.map(String.init) ?? "")
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(NimblePalette.textTertiary)
            .frame(width: DiffMetrics.lineNumberWidth, alignment: .trailing)
    }
}

// MARK: - Side-by-side rows

private struct AlignedDiffRow: Identifiable {
    let id: Int
    let left: DiffLine?
    let right: DiffLine?
}

private struct SideBySideCell: View {
    enum Side {
        case old
        case new
    }

    let line: DiffLine?
    let side: Side
    let width: CGFloat
    let language: SyntaxLanguage
    @AppStorage("settings.syntaxHighlighting") private var syntaxHighlighting = true

    var body: some View {
        HStack(spacing: 0) {
            if let line {
                Text(numberText(for: line))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(NimblePalette.textTertiary)
                    .frame(width: DiffMetrics.lineNumberWidth, alignment: .trailing)

                Text(DiffLineStyle.marker(for: line))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(DiffLineStyle.markerColor(for: line))
                    .frame(width: DiffMetrics.markerWidth)
                    .padding(.leading, 6)

                Text(SyntaxHighlighter.highlighted(DiffLineStyle.displayText(for: line), language: language, enabled: syntaxHighlighting))
                    .font(.system(size: 11.5, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.leading, DiffMetrics.textGap)

                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .frame(width: width, height: DiffMetrics.rowHeight, alignment: .leading)
        .background {
            if let line, let tint = DiffLineStyle.highlightColor(for: line) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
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
        case .addition: return NimblePalette.positive
        case .deletion: return NimblePalette.negative
        }
    }

    static func highlightColor(for line: DiffLine) -> Color? {
        switch line.kind {
        case .context: return nil
        case .addition: return NimblePalette.additionHighlight
        case .deletion: return NimblePalette.deletionHighlight
        }
    }

    static func displayText(for line: DiffLine) -> String {
        line.text.isEmpty ? " " : line.text
    }
}

/// Advance of one character of the 11.5pt monospaced code font, used to size
/// horizontally scrollable diff content.
private let diffMonospacedAdvance: CGFloat = {
    let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
    return ("0" as NSString).size(withAttributes: [.font: font]).width
}()
