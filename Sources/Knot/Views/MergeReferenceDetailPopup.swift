import DesignSystem
import GitKit
import SwiftUI

/// Identifies the modification detail popup opened from either the file
/// reference topology or the method reference tree.
struct MergeReferenceDetailRequest: Identifiable, Equatable {
    enum Kind: Equatable {
        case file
        case method
    }

    let id = UUID()
    let kind: Kind
    let filePath: String
    let symbol: MergeReferenceSymbol?
    let modifiedSymbolCount: Int?
    let directChildCount: Int?
    let descendantNodeCount: Int?
    let descendantFileCount: Int?
    let modifiedMethods: [String]
}

/// Modal modification detail card shown above the merge-review preview.
/// Sized responsively so it remains usable at the minimum preview height.
struct MergeReferenceDetailOverlay: View {
    let request: MergeReferenceDetailRequest
    let file: FileDiff?
    let onOpenDiff: (() -> Void)?
    let onClose: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let availableHeight = max(proxy.size.height - 88, 240)
            let height = min(540, availableHeight)
            KnotDetailOverlayContainer(height: height, onDismiss: onClose) {
                MergeReferenceDetailCard(
                    request: request,
                    file: file,
                    onOpenDiff: onOpenDiff,
                    onClose: onClose
                )
            }
        }
    }
}

private struct MergeReferenceDetailCard: View {
    let request: MergeReferenceDetailRequest
    let file: FileDiff?
    let onOpenDiff: (() -> Void)?
    let onClose: () -> Void

    private var fileName: String {
        (request.filePath as NSString).lastPathComponent
    }

    private var title: String {
        if request.kind == .method, let symbol = request.symbol {
            return symbolTitle(symbol)
        }
        return fileName
    }

    private var subtitle: String {
        if request.kind == .method, let symbol = request.symbol {
            if let line = symbol.lineLabel {
                return "\(symbol.filePath):\(line)"
            }
            return symbol.filePath
        }
        return request.filePath
    }

    private var accent: Color {
        if request.kind == .method, let symbol = request.symbol {
            return symbol.isModified ? KnotTheme.Colors.nimbleModified : KnotTheme.Colors.nimbleTextSecondary
        }
        return KnotTheme.Colors.nimbleModified
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if request.kind == .file, !request.modifiedMethods.isEmpty {
                methodStrip
            }
            KnotDivider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if file != nil || onOpenDiff != nil {
                KnotDivider()
                footer
            }
        }
        .frame(maxWidth: 800, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(accent.opacity(0.12))
                    .frame(width: 34, height: 34)
                if request.kind == .file {
                    FileTypeIcon(path: request.filePath, size: 17)
                } else if let symbol = request.symbol {
                    Image(systemName: symbolIcon(symbol.kind))
                        .font(KnotTheme.Fonts.bodySemibold)
                        .foregroundStyle(accent)
                } else {
                    Image(systemName: "doc.text")
                        .font(KnotTheme.Fonts.bodySemibold)
                        .foregroundStyle(accent)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: title)
                        .font(KnotTheme.Fonts.sheetTitle)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    headerBadges
                }
                Text(verbatim: subtitle)
                    .font(KnotTheme.Fonts.footnoteMono)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(subtitle)
            }

            Spacer(minLength: 8)

            if let file, file.additions + file.removals > 0 {
                HStack(spacing: 4) {
                    Text(verbatim: "+\(file.additions)")
                        .foregroundStyle(KnotTheme.Colors.nimblePositive)
                    Text(verbatim: "-\(file.removals)")
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                }
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
            }

            KnotCloseButton(
                diameter: 22,
                accessibilityLabel: L10n.t("关闭修改详情")
            ) {
                onClose()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var headerBadges: some View {
        if request.kind == .method, let symbol = request.symbol {
            if symbol.isModified {
                badge(L10n.t("修改"), color: KnotTheme.Colors.nimbleModified)
            } else if symbol.isInModifiedFile {
                badge(L10n.t("修改文件"), color: KnotTheme.Colors.nimbleTextSecondary)
            } else {
                badge(L10n.t("引用位置"), color: KnotTheme.Colors.nimbleTextSecondary)
            }
            if let direct = request.directChildCount {
                badge(L10n.tFormat("直接引用 %d", direct), color: KnotTheme.Colors.nimbleTextSecondary)
            }
            if let nodes = request.descendantNodeCount {
                badge(L10n.tFormat("下级方法 %d", nodes), color: KnotTheme.Colors.nimbleTextSecondary)
            }
            if let files = request.descendantFileCount {
                badge(L10n.tFormat("下级文件 %d", files), color: KnotTheme.Colors.nimbleModified)
            }
        } else {
            if let file, let status = changeLabel(file) {
                badge(L10n.t(status), color: changeColor(file))
            }
            if let count = request.modifiedSymbolCount {
                badge(L10n.tFormat("修改 %d", count), color: KnotTheme.Colors.nimbleTextSecondary)
            }
            if let files = request.descendantFileCount {
                badge(L10n.tFormat("下级文件 %d", files), color: KnotTheme.Colors.nimbleModified)
            }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(color.opacity(0.12), in: Capsule())
            .lineLimit(1)
    }

    private var methodStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                Text(L10n.t("修改方法"))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                ForEach(request.modifiedMethods, id: \.self) { name in
                    Text(verbatim: name)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(KnotTheme.Colors.nimbleModified)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(KnotTheme.Colors.nimbleModified.opacity(0.10), in: Capsule())
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }

    // MARK: - Diff / detail content

    private struct PreviewHunk {
        let hunk: DiffHunk
        let lineIndices: [Int]
    }

    private struct PreviewContent {
        let hunks: [PreviewHunk]
        let isTruncated: Bool
        let note: String?
    }

    private static let maxPreviewLines = 500

    @ViewBuilder
    private var content: some View {
        if let file, file.kind != .binary, !file.hunks.isEmpty {
            diffContent(file)
        } else if request.kind == .method,
                  let symbol = request.symbol,
                  !symbol.isModified {
            noticeContent(L10n.t("该引用方法所在文件未修改，没有可显示的代码差异。"))
        } else if let file, let notice = file.notice {
            noticeContent(notice)
        } else {
            noticeContent(L10n.t("该文件没有可显示的文本差异。"))
        }
    }

    private func fullPreview(for file: FileDiff) -> PreviewContent {
        var remaining = Self.maxPreviewLines
        var hunks: [PreviewHunk] = []
        var truncated = false
        for hunk in file.hunks {
            if remaining <= 0 {
                truncated = true
                break
            }
            let take = min(hunk.lines.count, remaining)
            hunks.append(
                PreviewHunk(hunk: hunk, lineIndices: Array(0..<take))
            )
            remaining -= take
            if take < hunk.lines.count {
                truncated = true
                break
            }
        }
        return PreviewContent(hunks: hunks, isTruncated: truncated, note: nil)
    }

    /// Keeps hunks that intersect the declaration's line range (old or new
    /// coordinates, covering deleted declarations and shifted diffs). If the
    /// method itself is unchanged, the file-level diff is shown with a note.
    private func focusedPreview(
        for file: FileDiff,
        startLine: Int,
        endLine: Int
    ) -> PreviewContent {
        let lower = min(startLine, endLine)
        let upper = max(startLine, endLine)
        var remaining = Self.maxPreviewLines
        var hunks: [PreviewHunk] = []
        var truncated = false
        for hunk in file.hunks {
            let newUpper = hunk.newStart + max(hunk.newCount, 1) - 1
            let oldUpper = hunk.oldStart + max(hunk.oldCount, 1) - 1
            let touchesNew = lower <= newUpper && upper >= hunk.newStart
            let touchesOld = lower <= oldUpper && upper >= hunk.oldStart
            guard touchesNew || touchesOld else { continue }
            if remaining <= 0 {
                truncated = true
                break
            }
            let take = min(hunk.lines.count, remaining)
            hunks.append(
                PreviewHunk(hunk: hunk, lineIndices: Array(0..<take))
            )
            remaining -= take
            if take < hunk.lines.count {
                truncated = true
                break
            }
        }
        return PreviewContent(hunks: hunks, isTruncated: truncated, note: nil)
    }

    private func previewContent(for file: FileDiff) -> PreviewContent {
        if request.kind == .method, let symbol = request.symbol {
            if !symbol.isModified {
                var full = fullPreview(for: file)
                full = PreviewContent(
                    hunks: full.hunks,
                    isTruncated: full.isTruncated,
                    note: L10n.t("该方法未被修改，以下显示所在文件的修改内容。")
                )
                return full
            }
            if let start = symbol.startLine {
                let focused = focusedPreview(
                    for: file,
                    startLine: start,
                    endLine: symbol.endLine ?? start
                )
                if !focused.hunks.isEmpty {
                    return focused
                }
                var fallback = fullPreview(for: file)
                fallback = PreviewContent(
                    hunks: fallback.hunks,
                    isTruncated: fallback.isTruncated,
                    note: L10n.t("未能在差异中定位该方法的修改行，以下显示所在文件修改内容。")
                )
                return fallback
            }
        }
        return fullPreview(for: file)
    }

    private func diffContent(_ file: FileDiff) -> some View {
        let preview = previewContent(for: file)
        return ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 0) {
                if file.isTruncated || preview.isTruncated {
                    Text(L10n.t("Diff 过大，仅显示前一部分内容"))
                        .font(KnotTheme.Fonts.captionMedium)
                        .foregroundStyle(KnotTheme.Colors.nimbleGroupOrange)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 4)
                }
                if let note = preview.note {
                    Text(verbatim: note)
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(KnotTheme.Colors.nimbleControlFill.opacity(0.55))
                }
                ForEach(preview.hunks.indices, id: \.self) { index in
                    let item = preview.hunks[index]
                    hunkHeader(item.hunk)
                    ForEach(item.lineIndices, id: \.self) { lineIndex in
                        MergeModificationDiffLine(line: item.hunk.lines[lineIndex])
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .background(KnotTheme.Colors.nimbleBackground)
    }

    private func hunkHeader(_ hunk: DiffHunk) -> some View {
        let section = hunk.section.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = "@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@"
        return HStack(spacing: 5) {
            Text(verbatim: range)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
            if !section.isEmpty {
                Text(verbatim: section)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KnotTheme.Colors.nimbleControlFill.opacity(0.55))
    }

    private func noticeContent(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.text")
                .font(.system(size: 23))
                .foregroundStyle(.tertiary)
            Text(verbatim: message)
                .font(KnotTheme.Fonts.bodyLarge)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let file {
                if let status = changeLabel(file) {
                    Text(verbatim: L10n.t(status))
                        .font(KnotTheme.Fonts.microSemibold)
                        .foregroundStyle(changeColor(file))
                }
                if !file.hunks.isEmpty {
                    Text(verbatim: L10n.tFormat("%d 块", file.hunks.count))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
            if let onOpenDiff {
                Button(action: onOpenDiff) {
                    HStack(spacing: 4) {
                        Text(L10n.t("查看完整差异"))
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(KnotTheme.Fonts.bodyMedium)
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
    }

    private func changeLabel(_ file: FileDiff) -> String? {
        if file.isNewFile { return "新增" }
        if file.isDeletedFile { return "删除" }
        if file.oldPath != file.newPath { return "重命名" }
        return nil
    }

    private func changeColor(_ file: FileDiff) -> Color {
        if file.isNewFile { return KnotTheme.Colors.nimblePositive }
        if file.isDeletedFile { return KnotTheme.Colors.nimbleNegative }
        return KnotTheme.Colors.nimbleGroupOrange
    }
}

/// One wrapped diff line inside the modification detail popup. Text wraps
/// instead of truncating so modified content stays readable.
private struct MergeModificationDiffLine: View {
    let line: DiffLine

    private var lineNumber: String {
        let number = line.kind == .deletion
            ? (line.oldLineNumber ?? line.newLineNumber)
            : (line.newLineNumber ?? line.oldLineNumber)
        return number.map(String.init) ?? ""
    }

    private var marker: String {
        switch line.kind {
        case .addition: return "+"
        case .deletion: return "-"
        case .context: return " "
        }
    }

    private var markerColor: Color {
        switch line.kind {
        case .addition: return KnotTheme.Colors.nimblePositive
        case .deletion: return KnotTheme.Colors.nimbleNegative
        case .context: return Color(nsColor: .tertiaryLabelColor)
        }
    }

    private var textColor: Color {
        switch line.kind {
        case .addition, .deletion: return KnotTheme.Colors.nimbleTextPrimary
        case .context: return KnotTheme.Colors.nimbleTextSecondary
        }
    }

    private var background: Color {
        switch line.kind {
        case .addition: return KnotTheme.Colors.nimblePositive.opacity(0.08)
        case .deletion: return KnotTheme.Colors.nimbleNegative.opacity(0.08)
        case .context: return .clear
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(verbatim: lineNumber)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 34, alignment: .trailing)
            Text(verbatim: marker)
                .font(KnotTheme.Fonts.footnoteSemiboldMono)
                .foregroundStyle(markerColor)
                .frame(width: 16, alignment: .center)
            Text(verbatim: line.text.isEmpty ? " " : line.text)
                .font(KnotTheme.Fonts.footnoteMono)
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
    }
}
