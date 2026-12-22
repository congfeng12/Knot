import DesignSystem
import Foundation
import GitKit
import SwiftUI

/// Page width choices for the native Markdown preview.
enum MarkdownPreviewWidth: String, CaseIterable, Identifiable {
    case regular
    case wide
    case full

    static let settingKey = "settings.markdownPreviewWidth"
    static let defaultWidth: MarkdownPreviewWidth = .regular

    var id: String { rawValue }

    var maxContentWidth: CGFloat? {
        switch self {
        case .regular: return 720
        case .wide: return 1080
        case .full: return nil
        }
    }

    var title: String {
        switch self {
        case .regular: return L10n.t("常规")
        case .wide: return L10n.t("超宽")
        case .full: return L10n.t("全宽")
        }
    }
}

/// Native Markdown preview used in the Changes diff pane, the staged pane and
/// the commit detail drawer. It loads the file at the relevant snapshot
/// (working tree, index or commit) and renders common Markdown blocks without
/// embedding a web view.
struct MarkdownPreviewView: View {
    @ObservedObject var model: RepoViewModel
    let path: String
    let source: FileContentSource
    let version: UInt64
    let pageWidth: MarkdownPreviewWidth

    @State private var state: LoadState
    @State private var reloadToken = 0

    private enum LoadState {
        case loading
        case loaded(String, stamp: String, blocks: [MarkdownBlock])
        case unavailable(String)
        case failed(String)
    }

    nonisolated private final class CachedPreview: NSObject {
        let stamp: String
        let text: String?

        init(stamp: String, text: String?) {
            self.stamp = stamp
            self.text = text
        }
    }

    nonisolated(unsafe) private static let workingTreeCache: NSCache<NSString, CachedPreview> = {
        let cache = NSCache<NSString, CachedPreview>()
        cache.countLimit = 12
        return cache
    }()

    init(
        model: RepoViewModel,
        path: String,
        source: FileContentSource,
        version: UInt64,
        pageWidth: MarkdownPreviewWidth = .regular
    ) {
        self.model = model
        self.path = path
        self.source = source
        self.version = version
        self.pageWidth = pageWidth
        // File stat/read happens in the async task below; constructing a
        // preview view must never block the main thread on a slow volume.
        _state = State(initialValue: .loading)
    }

    nonisolated private static func cacheKey(root: URL, path: String) -> NSString {
        "\(root.path)|\(path)" as NSString
    }

    nonisolated private static func fileStamp(root: URL, path: String) -> String {
        let url = root.appendingPathComponent(path)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return "missing"
        }
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        return "\(modified)-\(size)"
    }

    /// Unstaged files still render on the first frame, but body rebuilds reuse
    /// the stat-validated cache instead of re-reading and decoding the file.
    nonisolated private static func cachedWorkingTreeText(
        root: URL,
        path: String,
        repository: GitRepository
    ) throws -> (String, String?, Bool) {
        let stamp = fileStamp(root: root, path: path)
        let key = cacheKey(root: root, path: path)
        if let cached = workingTreeCache.object(forKey: key), cached.stamp == stamp {
            return (stamp, cached.text, true)
        }
        let text = try repository.workingTreeTextFile(path: path)
        return (stamp, text, false)
    }

    private var taskIdentity: String {
        "\(path)|\(sourceIdentity)|\(version)|\(reloadToken)"
    }

    private var sourceIdentity: String {
        switch source {
        case .workingTree: return "working-tree"
        case .index: return "index"
        case .commit(let oid): return "commit:\(oid)"
        }
    }

    var body: some View {
        Group {
            switch state {
            case .loading:
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.t("正在加载预览…"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let text, _, let blocks):
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    emptyPreview(L10n.t("文件为空"))
                } else {
                    MarkdownDocumentView(blocks: blocks, width: pageWidth)
                }
            case .unavailable(let message):
                emptyPreview(message)
            case .failed(let message):
                VStack(spacing: 9) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 18))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                    Text(verbatim: message)
                        .font(KnotTheme.Fonts.bodyLarge)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(L10n.t("Retry")) {
                        reloadToken += 1
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(KnotTheme.Colors.nimbleBackground)
        .task(id: taskIdentity) {
            await load()
        }
    }

    private func emptyPreview(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.text")
                .font(.system(size: 20))
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
            Text(verbatim: message)
                .font(KnotTheme.Fonts.bodyLarge)
                .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load() async {
        if case .workingTree = source {
            let root = model.repositoryURL
            let repository = model.session.repository
            let path = self.path
            do {
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try Self.cachedWorkingTreeText(root: root, path: path, repository: repository)
                }.value
                try Task.checkCancellation()
                let stamp = loaded.0
                if case .loaded(_, let loadedStamp, _) = state, loadedStamp == stamp {
                    return
                }
                let key = Self.cacheKey(root: root, path: path)
                Self.workingTreeCache.setObject(
                    Self.CachedPreview(stamp: stamp, text: loaded.1),
                    forKey: key
                )
                if let text = loaded.1 {
                    let blocks = await Task.detached(priority: .userInitiated) {
                        MarkdownParser.parse(text)
                    }.value
                    try Task.checkCancellation()
                    state = .loaded(text, stamp: stamp, blocks: blocks)
                } else {
                    state = .unavailable(L10n.t("文件在当前状态不存在，无法预览。"))
                }
            } catch is CancellationError {
                return
            } catch let error as GitError {
                if case .cancelled = error { return }
                guard !Task.isCancelled else { return }
                state = .failed(model.describe(error))
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(model.describe(error))
            }
            return
        }
        state = .loading
        do {
            let text = try await model.loadFileText(path: path, source: source)
            try Task.checkCancellation()
            if let text {
                let blocks = await Task.detached(priority: .userInitiated) {
                    MarkdownParser.parse(text)
                }.value
                try Task.checkCancellation()
                state = .loaded(text, stamp: sourceIdentity, blocks: blocks)
            } else {
                state = .unavailable(L10n.t("文件在当前状态不存在，无法预览。"))
            }
        } catch is CancellationError {
            return
        } catch let error as GitError {
            if case .cancelled = error { return }
            state = .failed(model.describe(error))
        } catch {
            state = .failed(model.describe(error))
        }
    }
}

// MARK: - Document renderer

private struct MarkdownDocumentView: View {
    let blocks: [MarkdownBlock]
    let width: MarkdownPreviewWidth
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("settings.syntaxHighlighting") private var syntaxHighlighting = true

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    blockView(block)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: width.maxContentWidth ?? .infinity, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(KnotTheme.Colors.nimbleBackground)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(text)
                .font(.system(size: headingSize(level), weight: .bold))
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, level <= 2 ? 8 : 4)
        case .paragraph(let text):
            Text(text)
                .font(KnotTheme.Fonts.calloutLarge)
                .lineSpacing(3)
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .listItem(let indent, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(verbatim: marker)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                    .frame(minWidth: 16, alignment: .trailing)
                Text(text)
                    .font(KnotTheme.Fonts.calloutLarge)
                    .lineSpacing(3)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(min(max(indent, 0), 6)) * 14)
        case .code(let language, let code):
            VStack(alignment: .leading, spacing: 5) {
                if let language, !language.isEmpty {
                    Text(verbatim: language.uppercased())
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(KnotTheme.Colors.nimbleTextTertiary)
                }
                Text(SyntaxHighlighter.highlightedCode(
                    code,
                    language: SyntaxLanguage(fenceLanguage: language),
                    enabled: syntaxHighlighting,
                    appearance: colorScheme == .dark ? "dark" : "light"
                ))
                    .font(KnotTheme.Fonts.bodyLargeMono)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                KnotTheme.Colors.nimbleControlFill,
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
            )
        case .quote(let text):
            HStack(alignment: .top, spacing: 9) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(KnotTheme.Colors.nimbleModified.opacity(0.45))
                    .frame(width: 3)
                Text(text)
                    .font(KnotTheme.Fonts.calloutLarge)
                    .lineSpacing(3)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 2)
        case .divider:
            Rectangle()
                .fill(KnotTheme.Colors.nimbleDivider)
                .frame(height: 1)
                .padding(.vertical, 4)
        case .table(let headers, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        ForEach(Array(headers.enumerated()), id: \.offset) { _, cell in
                            cellText(cell, bold: true)
                        }
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                cellText(cell, bold: false)
                            }
                        }
                    }
                }
                .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                KnotTheme.Colors.nimbleCardBackground.opacity(0.72),
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
            )
        }
    }

    @ViewBuilder
    private func cellText(_ text: AttributedString, bold: Bool) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: bold ? .semibold : .regular))
            .foregroundStyle(
                bold ? KnotTheme.Colors.nimbleTextPrimary : KnotTheme.Colors.nimbleTextSecondary
            )
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 22
        case 2: return 18
        case 3: return 15.5
        case 4: return 14
        case 5: return 13
        default: return 12.5
        }
    }
}

// MARK: - Block parser

private enum MarkdownBlock: Sendable {
    case heading(level: Int, text: AttributedString)
    case paragraph(AttributedString)
    case listItem(indent: Int, marker: String, text: AttributedString)
    case code(language: String?, text: String)
    case quote(AttributedString)
    case divider
    case table(headers: [AttributedString], rows: [[AttributedString]])
}

private enum MarkdownParser {
    static func parse(_ source: String) -> [MarkdownBlock] {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var index = 0
        var inComment = false

        while index < lines.count {
            let raw = lines[index]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)

            if inComment {
                if trimmed.contains("-->") { inComment = false }
                index += 1
                continue
            }
            if trimmed.hasPrefix("<!--") {
                if !trimmed.contains("-->") { inComment = true }
                index += 1
                continue
            }
            if trimmed.isEmpty {
                index += 1
                continue
            }

            if let fence = fenceMarker(trimmed) {
                let language = String(trimmed.dropFirst(fence.count))
                    .trimmingCharacters(in: .whitespaces)
                index += 1
                var codeLines: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fence) {
                        index += 1
                        break
                    }
                    codeLines.append(lines[index])
                    index += 1
                }
                blocks.append(.code(
                    language: language.isEmpty ? nil : language,
                    text: codeLines.joined(separator: "\n")
                ))
                continue
            }

            if let heading = heading(from: trimmed) {
                blocks.append(.heading(level: heading.level, text: inline(heading.text)))
                index += 1
                continue
            }

            if isHorizontalRule(trimmed) {
                blocks.append(.divider)
                index += 1
                continue
            }

            if trimmed.contains("|"),
               index + 1 < lines.count,
               isTableSeparator(lines[index + 1]) {
                let headers = splitTableRow(trimmed)
                index += 2
                var rows: [[String]] = []
                while index < lines.count {
                    let rowLine = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !rowLine.isEmpty, rowLine.contains("|") else { break }
                    if fenceMarker(rowLine) != nil || heading(from: rowLine) != nil { break }
                    var cells = splitTableRow(rowLine)
                    if cells.count < headers.count {
                        cells.append(contentsOf: repeatElement("", count: headers.count - cells.count))
                    } else if cells.count > headers.count {
                        cells = Array(cells.prefix(headers.count))
                    }
                    rows.append(cells)
                    index += 1
                }
                blocks.append(.table(
                    headers: headers.map(inline),
                    rows: rows.map { $0.map(inline) }
                ))
                continue
            }

            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while index < lines.count {
                    let quoteLine = lines[index].trimmingCharacters(in: .whitespaces)
                    guard quoteLine.hasPrefix(">") else { break }
                    var content = String(quoteLine.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quoteLines.append(content)
                    index += 1
                }
                blocks.append(.quote(inline(quoteLines.joined(separator: "\n"))))
                continue
            }

            if let item = listItem(from: raw) {
                var text = item.text
                index += 1
                while index < lines.count {
                    let nextRaw = lines[index]
                    let nextTrimmed = nextRaw.trimmingCharacters(in: .whitespaces)
                    guard !nextTrimmed.isEmpty,
                          leadingSpaces(nextRaw) > item.indent,
                          listItem(from: nextRaw) == nil,
                          !isBlockStart(nextTrimmed, lines: lines, index: index) else { break }
                    text += " " + nextTrimmed
                    index += 1
                }
                blocks.append(.listItem(
                    indent: item.indent,
                    marker: item.marker,
                    text: inline(text)
                ))
                continue
            }

            var paragraphLines: [String] = []
            while index < lines.count {
                let lineRaw = lines[index]
                let lineTrimmed = lineRaw.trimmingCharacters(in: .whitespaces)
                if lineTrimmed.isEmpty { break }
                if !paragraphLines.isEmpty && isBlockStart(lineTrimmed, lines: lines, index: index) {
                    break
                }
                if lineTrimmed.hasPrefix("<!--") { break }
                paragraphLines.append(lineTrimmed)
                index += 1
            }
            if paragraphLines.isEmpty {
                index += 1
            } else {
                blocks.append(.paragraph(inline(paragraphLines.joined(separator: " "))))
            }
        }
        return blocks
    }

    static func inline(_ raw: String) -> AttributedString {
        let withoutImages = raw.replacingOccurrences(
            of: #"!\[([^\]]*)\]\([^)]+\)"#,
            with: "$1",
            options: .regularExpression
        )
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        if let attributed = try? AttributedString(markdown: withoutImages, options: options) {
            return attributed
        }
        return AttributedString(withoutImages)
    }

    private static func isBlockStart(_ trimmed: String, lines: [String], index: Int) -> Bool {
        if fenceMarker(trimmed) != nil
            || heading(from: trimmed) != nil
            || isHorizontalRule(trimmed)
            || trimmed.hasPrefix(">")
            || listItem(from: trimmed) != nil
            || trimmed.hasPrefix("<!--") {
            return true
        }
        if trimmed.contains("|"), index + 1 < lines.count, isTableSeparator(lines[index + 1]) {
            return true
        }
        return false
    }

    private static func fenceMarker(_ trimmed: String) -> String? {
        if trimmed.hasPrefix("```") { return "```" }
        if trimmed.hasPrefix("~~~") { return "~~~" }
        return nil
    }

    private static func heading(from line: String) -> (level: Int, text: String)? {
        var hashes = 0
        for character in line {
            if character == "#" { hashes += 1 } else { break }
        }
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (hashes, text)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first,
              first == "-" || first == "*" || first == "_" else {
            return false
        }
        return compact.allSatisfy { $0 == first }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") { text.removeLast() }
        return text.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let cells = splitTableRow(line)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return false }
            let core = trimmed.replacingOccurrences(of: ":", with: "")
            return !core.isEmpty && core.allSatisfy { $0 == "-" }
        }
    }

    private static func leadingSpaces(_ raw: String) -> Int {
        var count = 0
        for character in raw {
            if character == " " {
                count += 1
            } else if character == "\t" {
                count += 4
            } else {
                break
            }
        }
        return count
    }

    private static func listItem(from raw: String) -> (indent: Int, marker: String, text: String)? {
        let indent = leadingSpaces(raw)
        let content = raw.trimmingCharacters(in: .whitespaces)
        guard let first = content.first else { return nil }
        if first == "-" || first == "*" || first == "+" {
            let rest = content.dropFirst()
            guard let separator = rest.first, separator == " " || separator == "\t" else { return nil }
            let text = rest.dropFirst().trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            return (indent: indent, marker: "•", text: text)
        }
        if first.isNumber {
            var cursor = content.startIndex
            while cursor < content.endIndex, content[cursor].isNumber {
                cursor = content.index(after: cursor)
            }
            guard cursor < content.endIndex,
                  content[cursor] == "." || content[cursor] == ")" else { return nil }
            let number = String(content[content.startIndex..<cursor])
            let afterMarker = content.index(after: cursor)
            guard afterMarker < content.endIndex,
                  content[afterMarker] == " " || content[afterMarker] == "\t" else { return nil }
            let text = content[content.index(after: afterMarker)...]
                .trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            return (indent: indent, marker: "\(number).", text: text)
        }
        return nil
    }
}
