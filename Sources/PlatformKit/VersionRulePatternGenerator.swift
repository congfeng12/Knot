import Foundation

/// 根据用户在文件内容中框选的版本号文本生成可重复匹配的正则规则。
/// 生成的规则仅包含一个捕获组（版本号），可直接用于 `.regex` 版本文件规则。
public enum VersionRulePatternError: Error, LocalizedError, Sendable {
    case emptySelection
    case multilineSelection
    case invalidSelection

    public var errorDescription: String? {
        switch self {
        case .emptySelection:
            return "请先在文件内容中框选版本号文本。"
        case .multilineSelection:
            return "请只框选同一行内的版本号文本。"
        case .invalidSelection:
            return "无法解析所选文本所在的行。"
        }
    }
}

public enum VersionRulePatternGenerator {
    /// 以 UTF-16 `NSRange`（NSTextView 选区格式）生成匹配规则。
    public static func pattern(in content: String, selectedRange: NSRange) throws -> String {
        let ns = content as NSString
        guard selectedRange.length > 0,
              selectedRange.location != NSNotFound,
              selectedRange.location >= 0,
              selectedRange.location + selectedRange.length <= ns.length else {
            throw VersionRulePatternError.emptySelection
        }
        let selected = ns.substring(with: selectedRange)
        guard !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VersionRulePatternError.emptySelection
        }
        guard !selected.contains("\n"), !selected.contains("\r") else {
            throw VersionRulePatternError.multilineSelection
        }
        guard selected.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw VersionRulePatternError.multilineSelection
        }

        let lineRange = ns.lineRange(for: selectedRange)
        var line = ns.substring(with: lineRange)
        if line.hasSuffix("\n") { line.removeLast() }
        if line.hasSuffix("\r") { line.removeLast() }
        let lineContentLength = (line as NSString).length
        let prefixLength = selectedRange.location - lineRange.location
        let suffixStart = selectedRange.location + selectedRange.length
        let suffixLength = lineRange.location + lineContentLength - suffixStart
        guard prefixLength >= 0, suffixLength >= 0 else {
            throw VersionRulePatternError.invalidSelection
        }
        let linePrefix = (line as NSString).substring(
            with: NSRange(location: 0, length: prefixLength)
        )
        let lineSuffix = (line as NSString).substring(
            with: NSRange(location: suffixStart - lineRange.location, length: suffixLength)
        )
        let tokenPattern: String
        if selected.range(
            of: #"^[A-Za-z0-9][A-Za-z0-9._+~-]*$"#,
            options: .regularExpression
        ) != nil {
            tokenPattern = #"([A-Za-z0-9][A-Za-z0-9._+~-]*)"#
        } else {
            tokenPattern = #"([^\s<>"']+)"#
        }

        let lineStarts = lineStartOffsets(in: ns)
        var lowerLine = lineStarts.lastIndex(where: { $0 <= lineRange.location }) ?? 0
        var upperLine = lowerLine
        var bestPattern = escaped(linePrefix) + tokenPattern + escaped(lineSuffix)
        var contextPrefix = linePrefix
        var contextSuffix = lineSuffix

        func patternString() -> String {
            escaped(contextPrefix) + tokenPattern + escaped(contextSuffix)
        }

        func isUnique(_ pattern: String) -> Bool {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
            return regex.numberOfMatches(
                in: content,
                range: NSRange(location: 0, length: ns.length)
            ) == 1
        }

        if isUnique(bestPattern) {
            return bestPattern
        }

        // 同一行模板（如 plist 的 `<string>...</string>`）可能多次出现，
        // 逐行扩展上下文直到唯一命中，同时保持只有一个版本号捕获组。
        for _ in 0..<8 {
            var expanded = false
            if lowerLine > 0 {
                let previousRange = lineContentRange(lineStarts[lowerLine - 1], in: ns)
                let previous = ns.substring(with: previousRange)
                contextPrefix = previous + "\n" + contextPrefix
                lowerLine -= 1
                expanded = true
            }
            if upperLine + 1 < lineStarts.count {
                let nextRange = lineContentRange(lineStarts[upperLine + 1], in: ns)
                let next = ns.substring(with: nextRange)
                contextSuffix += "\n" + next
                upperLine += 1
                expanded = true
            }
            guard expanded else { break }
            bestPattern = patternString()
            if isUnique(bestPattern) {
                return bestPattern
            }
        }
        return bestPattern
    }

    /// 如果框选位置位于 YAML 映射的 key 或其 value 上，返回该行的 key 名称。
    /// 返回 key 后可直接使用 `.yaml` 字段规则更新后面（或该变量名对应）的值，无需正则。
    public static func yamlFieldName(in content: String, selectedRange: NSRange) -> String? {
        let ns = content as NSString
        guard selectedRange.length > 0,
              selectedRange.location != NSNotFound,
              selectedRange.location >= 0,
              selectedRange.location + selectedRange.length <= ns.length else {
            return nil
        }
        let selected = ns.substring(with: selectedRange)
        guard !selected.contains("\n"), !selected.contains("\r") else { return nil }
        let lineRange = ns.lineRange(for: selectedRange)
        var line = ns.substring(with: lineRange)
        if line.hasSuffix("\n") { line.removeLast() }
        if line.hasSuffix("\r") { line.removeLast() }
        let lineLength = (line as NSString).length
        let contentEnd = lineRange.location + lineLength
        guard selectedRange.location + selectedRange.length <= contentEnd else { return nil }
        let trimmedLine = line.trimmingCharacters(in: .whitespaces)
        guard !trimmedLine.hasPrefix("#"),
              let regex = try? NSRegularExpression(
                  pattern: #"^([ \t]*)([A-Za-z0-9_.-]+)[ \t]*:[ \t]*["']?([^\s"'#]+)"#,
                  options: []
              ),
              let match = regex.firstMatch(
                  in: line,
                  range: NSRange(location: 0, length: lineLength)
              ),
              match.numberOfRanges > 3 else {
            return nil
        }
        let keyRange = NSRange(
            location: lineRange.location + match.range(at: 2).location,
            length: match.range(at: 2).length
        )
        let valueRange = NSRange(
            location: lineRange.location + match.range(at: 3).location,
            length: match.range(at: 3).length
        )
        let selection = NSRange(location: selectedRange.location, length: selectedRange.length)
        let overlapsKey = NSIntersectionRange(selection, keyRange).length > 0
        let overlapsValue = NSIntersectionRange(selection, valueRange).length > 0
        guard overlapsKey || overlapsValue else { return nil }
        return ns.substring(with: keyRange)
    }

    /// 根据已保存的正则规则定位捕获组 1（版本号）在当前文件内容中的范围，
    /// 用于再次打开框选面板时恢复并高亮上一次的选择。
    public static func captureRange(of pattern: String, in content: String) -> NSRange? {
        guard !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        let ns = content as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: content, range: fullRange),
              match.numberOfRanges >= 2 else {
            return nil
        }
        let range = match.range(at: 1)
        guard range.location != NSNotFound,
              range.length > 0,
              NSMaxRange(range) <= ns.length else {
            return nil
        }
        return range
    }

    private static func lineStartOffsets(in ns: NSString) -> [Int] {
        var starts: [Int] = [0]
        var index = 0
        while index < ns.length {
            let range = ns.lineRange(for: NSRange(location: index, length: 0))
            let next = range.location + range.length
            if next <= index { break }
            if next < ns.length {
                starts.append(next)
            }
            index = next
        }
        return starts
    }

    private static func lineContentRange(_ start: Int, in ns: NSString) -> NSRange {
        guard start >= 0, start < ns.length else { return NSRange(location: start, length: 0) }
        let full = ns.lineRange(for: NSRange(location: start, length: 0))
        var length = full.length
        while length > 0 {
            let char = ns.character(at: start + length - 1)
            if char == 10 || char == 13 { length -= 1 } else { break }
        }
        return NSRange(location: start, length: length)
    }

    private static func escaped(_ literal: String) -> String {
        NSRegularExpression.escapedPattern(for: literal)
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
    }
}
