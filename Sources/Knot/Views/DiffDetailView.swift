import AppKit
import DesignSystem
import GitKit
import SwiftUI

// MARK: - Diff detail

/// Detail pane: commit detail, file diff (unified or side-by-side) or an empty hint.
struct DiffDetailView: View {
    @ObservedObject var model: RepoViewModel

    var body: some View {
        Group {
            if model.section == .history {
                // History owns the detail pane: never show a stale file diff from
                // the Changes tab when the user switched sections.
                if let commit = model.selectedCommit {
                    CommitDetailView(commit: commit, diffs: model.commitDetailDiffs)
                } else {
                    ContentUnavailableView(
                        "选择一个提交",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("在历史列表中选择提交以查看改动。")
                    )
                }
            } else if let commit = model.selectedCommit {
                CommitDetailView(commit: commit, diffs: model.commitDetailDiffs)
            } else if let file = model.selectedDiff {
                FileDiffView(model: model, file: file)
            } else {
                ContentUnavailableView(
                    "选择一个变更",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("在中间栏选择文件以查看差异；⌘K 打开命令面板。")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(KnotTheme.Colors.contentBackground)
    }
}

// MARK: - File diff

struct FileDiffView: View {
    @ObservedObject var model: RepoViewModel
    let file: FileDiff

    @State private var hunkToDiscard: DiffHunk?

    private var isUntracked: Bool { file.kind == .untracked }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(KnotTheme.Colors.divider)
                .frame(height: 1)
            content
        }
        .confirmationDialog(
            "丢弃这个 chunk？",
            isPresented: Binding(
                get: { hunkToDiscard != nil },
                set: { if !$0 { hunkToDiscard = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("丢弃", role: .destructive) {
                if let hunk = hunkToDiscard {
                    hunkToDiscard = nil
                    Task { await model.discard(hunk: hunk, in: file) }
                }
            }
            Button("取消", role: .cancel) { hunkToDiscard = nil }
        } message: {
            Text("该 hunk 的工作区改动将被删除，且无法通过 Knot 撤销。")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.text")
                .font(.system(size: 11))
                .foregroundStyle(KnotTheme.Colors.secondaryText)

            Text(file.displayPath)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(file.displayPath)

            if file.additions > 0 {
                Text("+\(file.additions)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.additionText)
            }
            if file.removals > 0 {
                Text("-\(file.removals)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.deletionText)
            }

            if model.showWholeFile {
                Text("完整文件")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(KnotTheme.Colors.secondaryText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        KnotTheme.Colors.rowSelection,
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
            }

            Spacer(minLength: 8)

            if isUntracked {
                Text("未跟踪")
                    .font(.system(size: 10))
                    .foregroundStyle(KnotTheme.Colors.tertiaryText)
            } else if model.selectedDiffIsStaged {
                Text("已暂存")
                    .font(.system(size: 10))
                    .foregroundStyle(KnotTheme.Colors.tertiaryText)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(KnotTheme.Colors.listHighlight.opacity(0.45))
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if file.kind == .binary {
            unavailable("二进制文件", systemImage: "doc.zipper", description: "无法显示文本差异。")
        } else if file.hunks.isEmpty {
            unavailable("没有差异", systemImage: "equal.circle", description: "文件内容与版本库一致。")
        } else if model.diffLayout == .sideBySide {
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
                                UnifiedDiffLineRow(line: hunk.lines[lineIndex])
                            }
                        }
                        .padding(.top, index == 0 ? 10 : 18)
                    }
                }
                .padding(.bottom, 20)
                .frame(width: contentWidth, alignment: .leading)
            }
        }
    }

    // MARK: Side-by-side layout

    private var sideBySideContent: some View {
        GeometryReader { proxy in
            let minimumColumn = max(proxy.size.width / 2, 140)
            let sideWidths = estimatedSideWidths
            let columnWidth = max(minimumColumn, sideWidths.old, sideWidths.new)
            let contentWidth = columnWidth * 2 + 1
            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(file.hunks.indices, id: \.self) { index in
                        sideBySideChunk(index: index, columnWidth: columnWidth)
                            .padding(.top, index == 0 ? 10 : 18)
                    }
                }
                .padding(.bottom, 20)
                .frame(width: max(contentWidth, proxy.size.width), alignment: .leading)
            }
        }
    }

    private func sideBySideChunk(index: Int, columnWidth: CGFloat) -> some View {
        let hunk = file.hunks[index]
        let rows = Self.alignedRows(for: hunk)
        return VStack(alignment: .leading, spacing: 0) {
            chunkHeader(hunk, index: index)
            ForEach(rows) { row in
                HStack(spacing: 0) {
                    SideBySideCell(line: row.left, side: .old, width: columnWidth)
                    Rectangle()
                        .fill(KnotTheme.Colors.divider)
                        .frame(width: 1)
                    SideBySideCell(line: row.right, side: .new, width: columnWidth)
                }
                .frame(height: 21.5)
            }
        }
    }

    // MARK: Chunk header

    private func chunkHeader(_ hunk: DiffHunk, index: Int) -> some View {
        let start = hunk.newStart
        let end = hunk.newStart + max(hunk.newCount - 1, 0)
        return HunkHeaderView(
            title: "Chunk \(index + 1): Lines \(start) – \(end)",
            isStaged: model.selectedDiffIsStaged,
            showsActions: !isUntracked,
            onStage: { Task { await model.stage(hunk: hunk, in: file) } },
            onUnstage: { Task { await model.unstage(hunk: hunk, in: file) } },
            onDiscard: { hunkToDiscard = hunk }
        )
    }

    // MARK: Width estimation (for horizontal scrolling + full-width highlights)

    private var estimatedUnifiedWidth: CGFloat {
        let longest = file.hunks.reduce(0) { partial, hunk in
            max(partial, hunk.lines.reduce(0) { max($0, Self.displayLength(of: $1.text)) })
        }
        // two 34pt line-number columns + 12pt marker + text + trailing slack
        return 34 * 2 + 12 + CGFloat(longest) * diffMonospacedAdvance + 44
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
        // one 34pt line-number column + 12pt marker + text + trailing slack
        return (
            old: 34 + 12 + CGFloat(oldLongest) * diffMonospacedAdvance + 28,
            new: 34 + 12 + CGFloat(newLongest) * diffMonospacedAdvance + 28
        )
    }

    /// Tabs are rendered wider than a single character; account for that when estimating.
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
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(KnotTheme.Colors.secondaryText)
                .lineLimit(1)

            Spacer(minLength: 8)

            if showsActions {
                if isStaged {
                    HunkActionButton(title: "取消暂存 chunk", action: onUnstage)
                } else {
                    HunkActionButton(title: "暂存 chunk", action: onStage)
                    HunkActionButton(title: "丢弃 chunk", action: onDiscard)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 4)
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
                .foregroundStyle(isHovered ? KnotTheme.Colors.accent : KnotTheme.Colors.secondaryText)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Unified rows

private struct UnifiedDiffLineRow: View {
    let line: DiffLine

    var body: some View {
        HStack(spacing: 0) {
            lineNumber(line.oldLineNumber)
            lineNumber(line.newLineNumber)

            HStack(spacing: 0) {
                Text(DiffLineStyle.marker(for: line))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(DiffLineStyle.markerColor(for: line))
                    .frame(width: 12, alignment: .center)

                Text(DiffLineStyle.displayText(for: line))
                    .font(KnotTheme.Fonts.code)
                    .foregroundStyle(DiffLineStyle.textColor(for: line))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { highlight }
        }
        .frame(height: 21.5)
    }

    private func lineNumber(_ number: Int?) -> some View {
        Text(number.map(String.init) ?? "")
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(KnotTheme.Colors.tertiaryText)
            .padding(.trailing, 4)
            .frame(width: 34, alignment: .trailing)
    }

    @ViewBuilder
    private var highlight: some View {
        if let color = DiffLineStyle.highlightColor(for: line) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(color)
                .padding(.horizontal, 2)
        }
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

    var body: some View {
        HStack(spacing: 0) {
            if let line {
                Text(numberText(for: line))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.tertiaryText)
                    .padding(.trailing, 4)
                    .frame(width: 34, alignment: .trailing)

                HStack(spacing: 0) {
                    Text(DiffLineStyle.marker(for: line))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DiffLineStyle.markerColor(for: line))
                        .frame(width: 12, alignment: .center)

                    Text(DiffLineStyle.displayText(for: line))
                        .font(KnotTheme.Fonts.code)
                        .foregroundStyle(DiffLineStyle.textColor(for: line))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { highlight(for: line) }
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(width: width, height: 21.5, alignment: .leading)
        .clipped()
    }

    private func numberText(for line: DiffLine) -> String {
        let number = side == .old ? line.oldLineNumber : line.newLineNumber
        return number.map(String.init) ?? ""
    }

    @ViewBuilder
    private func highlight(for line: DiffLine) -> some View {
        if let color = DiffLineStyle.highlightColor(for: line) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(color)
                .padding(.horizontal, 2)
        }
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
        case .addition: return KnotTheme.Colors.additionText
        case .deletion: return KnotTheme.Colors.deletionText
        }
    }

    static func textColor(for line: DiffLine) -> Color {
        switch line.kind {
        case .context: return .primary
        case .addition: return KnotTheme.Colors.additionText
        case .deletion: return KnotTheme.Colors.deletionText
        }
    }

    static func highlightColor(for line: DiffLine) -> Color? {
        switch line.kind {
        case .context: return nil
        case .addition: return KnotTheme.Colors.additionHighlight
        case .deletion: return KnotTheme.Colors.deletionHighlight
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

// MARK: - Commit detail

struct CommitDetailView: View {
    let commit: Commit
    let diffs: [FileDiff]

    private var totalAdditions: Int { diffs.reduce(0) { $0 + $1.additions } }
    private var totalRemovals: Int { diffs.reduce(0) { $0 + $1.removals } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summaryCard
                filesSection
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Summary

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(commit.subject.isEmpty ? "(无提交信息)" : commit.subject)
                    .font(.system(size: 15, weight: .semibold))
                    .textSelection(.enabled)
                if commit.isMerge {
                    Text("Merge")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(KnotTheme.Colors.secondaryText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            KnotTheme.Colors.rowSelection,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                }
            }

            if !commit.body.isEmpty {
                Text(commit.body)
                    .font(.system(size: 12))
                    .foregroundStyle(KnotTheme.Colors.secondaryText)
                    .lineSpacing(2)
                    .textSelection(.enabled)
            }

            HStack(spacing: 14) {
                meta("提交", commit.shortOID, monospaced: true)
                meta("作者", commit.authorName)
                meta("时间", Self.dateFormatter.string(from: commit.authorDate))
            }
            .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.listHighlight.opacity(0.5),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }

    private func meta(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(KnotTheme.Colors.tertiaryText)
            Text(value)
                .font(
                    monospaced
                        ? .system(size: 10.5, design: .monospaced)
                        : .system(size: 11)
                )
                .foregroundStyle(KnotTheme.Colors.secondaryText)
                .lineLimit(1)
        }
    }

    // MARK: Files

    private var filesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("变更文件 \(diffs.count)")
                    .font(KnotTheme.Fonts.sectionHeader)
                    .foregroundStyle(KnotTheme.Colors.secondaryText)
                if totalAdditions > 0 {
                    Text("+\(totalAdditions)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(KnotTheme.Colors.additionText)
                }
                if totalRemovals > 0 {
                    Text("-\(totalRemovals)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(KnotTheme.Colors.deletionText)
                }
                Spacer(minLength: 0)
            }

            if diffs.isEmpty {
                Text("没有文件差异")
                    .font(.system(size: 11.5))
                    .foregroundStyle(KnotTheme.Colors.tertiaryText)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 2) {
                    ForEach(diffs) { diff in
                        fileRow(diff)
                    }
                }
            }
        }
    }

    private func fileRow(_ diff: FileDiff) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.text")
                .font(.system(size: 10))
                .foregroundStyle(KnotTheme.Colors.tertiaryText)

            Text(diff.displayPath)
                .font(.system(size: 11.5, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(diff.displayPath)

            Spacer(minLength: 8)

            if diff.additions > 0 {
                Text("+\(diff.additions)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.additionText)
            }
            if diff.removals > 0 {
                Text("-\(diff.removals)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.deletionText)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            Color.primary.opacity(0.035),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}
