import Foundation

/// AI 针对单个冲突文件返回的解决建议：说明文本与可选的完整文件内容。
public struct AIResolvedConflictSuggestion: Equatable, Sendable {
    public let explanation: String
    public let resolvedContent: String?

    public init(explanation: String, resolvedContent: String?) {
        self.explanation = explanation
        self.resolvedContent = resolvedContent
    }
}

/// 解析 AI 合并冲突解决回复：提取解决说明与「完整文件内容」代码块。
public enum AIResolvedConflictSuggestionParser {
    private static let contentMarker = "【完整文件内容】"

    public static func parse(_ response: String) -> AIResolvedConflictSuggestion {
        let normalized = response.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        let markerLineIndex = lines.firstIndex { $0.contains(contentMarker) }
        let searchStart = markerLineIndex.map { $0 + 1 } ?? 0
        let block = extractFencedBlock(from: lines, startingAt: searchStart)
            ?? (markerLineIndex != nil ? extractFencedBlock(from: lines, startingAt: 0) : nil)

        let explanationEnd = block?.openingLine ?? markerLineIndex ?? lines.count
        var explanationLines = Array(lines[0..<explanationEnd])
        if let first = explanationLines.first,
           let markerRange = first.range(of: contentMarker) {
            let prefix = String(first[..<markerRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            explanationLines = prefix.isEmpty ? [] : [prefix]
        }
        if let markerLineIndex, explanationLines.count > markerLineIndex {
            explanationLines = Array(explanationLines[0..<markerLineIndex])
        }
        let explanation = explanationLines
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return AIResolvedConflictSuggestion(
            explanation: explanation.isEmpty ? normalized.trimmingCharacters(in: .whitespacesAndNewlines) : explanation,
            resolvedContent: block?.content
        )
    }

    private struct FencedBlock {
        let openingLine: Int
        let content: String
    }

    private static func extractFencedBlock(
        from lines: [String],
        startingAt start: Int
    ) -> FencedBlock? {
        guard start >= 0, start < lines.count else { return nil }
        var openingLine: Int?
        for index in start..<lines.count {
            if lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                openingLine = index
                break
            }
        }
        guard let openingLine else { return nil }
        var closingLine: Int?
        if openingLine + 1 < lines.count {
            for index in (openingLine + 1)..<lines.count
            where lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                closingLine = index
                break
            }
        }
        guard let closingLine, closingLine > openingLine else { return nil }
        let contentLines = Array(lines[(openingLine + 1)..<closingLine])
        return FencedBlock(
            openingLine: openingLine,
            content: contentLines.joined(separator: "\n")
        )
    }
}
