import Foundation

/// Parses unified diff output produced by
/// `git -c core.quotePath=false diff --no-color --no-ext-diff -U3`.
///
/// Supported: multiple files, new/deleted files, renames/copies, binary files,
/// `GIT binary patch` payloads, multi-hunk text diffs and
/// `\ No newline at end of file` markers. Combined (`@@@`) diffs are simply
/// dropped; callers that read merge commits treat that as "no diff".
public enum DiffParser {
    public static func parse(_ data: Data) throws -> [FileDiff] {
        try parse(data, allowTruncatedTail: false)
    }

    /// Parses unified diff output. With `allowTruncatedTail`, an incomplete
    /// trailing hunk is dropped and the last file is marked truncated instead
    /// of showing a half-rendered hunk.
    public static func parse(_ data: Data, allowTruncatedTail: Bool) throws -> [FileDiff] {
        let output = String(decoding: data, as: UTF8.self)
        guard !output.isEmpty else { return [] }

        var lines = output.components(separatedBy: "\n")
        if lines.last?.isEmpty == true { lines.removeLast() }

        var results: [FileDiff] = []
        var builder: FileBuilder?
        var hunk: HunkBuilder?
        var inHunk = false
        var skippingBinaryPatch = false
        var tailTruncated = false

        func finishPendingHunk(appendTo current: FileBuilder?) {
            guard let pending = hunk else { return }
            if allowTruncatedTail && !pending.isComplete {
                tailTruncated = true
            } else if let current {
                current.hunks.append(pending.build())
            }
            hunk = nil
            inHunk = false
        }

        func finishFile() {
            finishPendingHunk(appendTo: builder)
            guard let finished = builder else {
                tailTruncated = false
                return
            }
            builder = nil
            if allowTruncatedTail && tailTruncated && finished.hunks.isEmpty
                && !finished.isBinary && !finished.isNewFile && !finished.isDeletedFile
                && finished.oldMode == nil && finished.newMode == nil {
                tailTruncated = false
                return
            }
            if let fileDiff = finished.makeFileDiff(
                truncated: allowTruncatedTail && tailTruncated
            ) {
                results.append(fileDiff)
            }
            tailTruncated = false
        }

        for line in lines {
            // `GIT binary patch` payload lines are opaque until the next header.
            if skippingBinaryPatch {
                if DiffParser.isFileHeader(line) { skippingBinaryPatch = false } else { continue }
            }

            if line.hasPrefix("diff --git ") {
                finishFile()
                builder = FileBuilder(diffLine: line)
                continue
            }
            if line.hasPrefix("diff --cc ") || line.hasPrefix("diff --combined ") {
                finishFile()
                builder = FileBuilder(combinedLine: line)
                continue
            }
            if line.hasPrefix("@@ ") {
                guard let current = builder else { continue }
                finishPendingHunk(appendTo: current)
                guard let parsed = DiffParser.parseHunkHeader(line) else {
                    throw GitError.invalidOutput(command: "diff", detail: "无法解析 hunk 头：\(line)")
                }
                hunk = HunkBuilder(parsed: parsed)
                inHunk = true
                continue
            }
            if line.hasPrefix("@@@") {
                // Combined diff (merge commit): mark the file unsupported so it
                // is dropped instead of producing a half-parsed result.
                if let current = builder {
                    finishPendingHunk(appendTo: current)
                    current.hunks.removeAll()
                    current.combined = true
                }
                hunk = nil
                inHunk = false
                continue
            }
            if inHunk, let currentHunk = hunk {
                if line.hasPrefix("\\") {
                    // The marker applies to the hunk line immediately above it.
                    currentHunk.markNoNewline()
                    continue
                }
                if let first = line.first, first == " " || first == "+" || first == "-" {
                    currentHunk.consume(line)
                    continue
                }
                // Anything else terminates the hunk; fall through to metadata.
                finishPendingHunk(appendTo: builder)
            }
            guard let current = builder else { continue }

            if line.hasPrefix("new file mode") {
                current.isNewFile = true
                current.newMode = DiffParser.parseMode(line, prefix: "new file mode ")
            } else if line.hasPrefix("deleted file mode") {
                current.isDeletedFile = true
                current.oldMode = DiffParser.parseMode(line, prefix: "deleted file mode ")
            } else if line.hasPrefix("old mode ") {
                current.oldMode = DiffParser.parseMode(line, prefix: "old mode ")
            } else if line.hasPrefix("new mode ") {
                current.newMode = DiffParser.parseMode(line, prefix: "new mode ")
            } else if line.hasPrefix("rename from ") {
                current.oldPath = DiffParser.unquoteGitPath(String(line.dropFirst("rename from ".count)))
            } else if line.hasPrefix("rename to ") {
                current.newPath = DiffParser.unquoteGitPath(String(line.dropFirst("rename to ".count)))
            } else if line.hasPrefix("copy from ") {
                current.oldPath = DiffParser.unquoteGitPath(String(line.dropFirst("copy from ".count)))
            } else if line.hasPrefix("copy to ") {
                current.newPath = DiffParser.unquoteGitPath(String(line.dropFirst("copy to ".count)))
            } else if line.hasPrefix("--- ") {
                if let path = DiffParser.parseMarkerPath(line, prefix: "--- ") {
                    current.oldPath = path
                }
            } else if line.hasPrefix("+++ ") {
                if let path = DiffParser.parseMarkerPath(line, prefix: "+++ ") {
                    current.newPath = path
                }
            } else if line.hasPrefix("Binary files ") {
                current.isBinary = true
                if let paths = DiffParser.parseBinaryLine(line) {
                    if !paths.old.isEmpty { current.oldPath = paths.old }
                    if !paths.new.isEmpty { current.newPath = paths.new }
                }
            } else if line.hasPrefix("GIT binary patch") {
                current.isBinary = true
                skippingBinaryPatch = true
            }
            // Everything else (`index`, mode lines, similarity index, …) is
            // metadata that does not affect the model.
        }

        finishFile()
        return results
    }

    // MARK: - Headers and paths

    private static func parseMode(_ line: String, prefix: String) -> String? {
        let mode = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return mode.isEmpty ? nil : mode
    }

    private static func isFileHeader(_ line: String) -> Bool {
        line.hasPrefix("diff --git ") || line.hasPrefix("diff --cc ") || line.hasPrefix("diff --combined ")
    }

    /// Splits the part after `diff --git ` into the old and new path.
    ///
    /// Git separates the two paths with a single space, which is ambiguous when
    /// paths contain spaces. For the common case (no rename) both sides are the
    /// same path, so the split point is the occurrence where
    /// `a/<path> == b/<path>`. Renames carry explicit `rename from/to` lines, so
    /// a failed split is harmless — those lines fill the paths in later.
    static func splitDiffGitPaths(_ rest: String) -> (String, String)? {
        guard !rest.isEmpty else { return nil }

        if rest.hasPrefix("\"") {
            guard let (firstToken, afterFirst) = readQuotedToken(rest) else { return nil }
            var remainder = rest[afterFirst...]
            while remainder.first == " " { remainder = remainder.dropFirst() }
            let secondRaw: String
            if remainder.hasPrefix("\"") {
                guard let (secondToken, _) = readQuotedToken(String(remainder)) else { return nil }
                secondRaw = secondToken
            } else {
                secondRaw = String(remainder)
            }
            return (stripGitPrefix(unquoteGitPath(firstToken)), stripGitPrefix(unquoteGitPath(secondRaw)))
        }

        var searchStart = rest.startIndex
        while let range = rest.range(of: " b/", range: searchStart..<rest.endIndex) {
            let left = stripGitPrefix(String(rest[..<range.lowerBound]))
            let right = stripGitPrefix("b/" + String(rest[range.upperBound...]))
            if !left.isEmpty && left == right { return (left, right) }
            searchStart = range.upperBound
        }
        // Best effort: split at the last " b/" separator.
        if let range = rest.range(of: " b/", options: .backwards) {
            let left = stripGitPrefix(String(rest[..<range.lowerBound]))
            let right = stripGitPrefix("b/" + String(rest[range.upperBound...]))
            if !left.isEmpty && !right.isEmpty { return (left, right) }
        }
        return nil
    }

    private static func stripGitPrefix(_ path: String) -> String {
        if path.hasPrefix("a/") || path.hasPrefix("b/") { return String(path.dropFirst(2)) }
        return path
    }

    /// Extracts a path from a `--- ` / `+++ ` marker line. Git appends a tab to
    /// paths containing spaces; quoted paths are C-escaped.
    private static func parseMarkerPath(_ line: String, prefix: String) -> String? {
        var raw = String(line.dropFirst(prefix.count))
        if raw.hasPrefix("\"") {
            guard let (token, _) = readQuotedToken(raw) else { return nil }
            return stripGitPrefix(unquoteGitPath(token))
        }
        if let tab = raw.firstIndex(of: "\t") { raw = String(raw[..<tab]) }
        guard !raw.isEmpty else { return nil }
        if raw == "/dev/null" { return raw }
        return stripGitPrefix(raw)
    }

    /// Parses `Binary files <old> and <new> differ`.
    static func parseBinaryLine(_ line: String) -> (old: String, new: String)? {
        guard line.hasPrefix("Binary files "), line.hasSuffix(" differ") else { return nil }
        let body = String(line.dropFirst("Binary files ".count).dropLast(" differ".count))
        guard !body.isEmpty else { return nil }

        if body.hasPrefix("\"") {
            guard let (firstToken, afterFirst) = readQuotedToken(body) else { return nil }
            var remainder = body[afterFirst...]
            while remainder.first == " " { remainder = remainder.dropFirst() }
            guard remainder.hasPrefix("and ") else { return nil }
            remainder = remainder.dropFirst("and ".count)
            let secondRaw: String
            if remainder.hasPrefix("\"") {
                guard let (secondToken, _) = readQuotedToken(String(remainder)) else { return nil }
                secondRaw = secondToken
            } else {
                secondRaw = String(remainder)
            }
            return (
                stripGitPrefixSafely(unquoteGitPath(firstToken)),
                stripGitPrefixSafely(unquoteGitPath(secondRaw))
            )
        }

        var searchStart = body.startIndex
        while let range = body.range(of: " and ", range: searchStart..<body.endIndex) {
            let left = stripGitPrefixSafely(String(body[..<range.lowerBound]))
            let right = stripGitPrefixSafely(String(body[range.upperBound...]))
            if !left.isEmpty && left == right { return (left, right) }
            searchStart = range.upperBound
        }
        if let range = body.range(of: " and ") {
            return (
                stripGitPrefixSafely(String(body[..<range.lowerBound])),
                stripGitPrefixSafely(String(body[range.upperBound...]))
            )
        }
        return nil
    }

    private static func stripGitPrefixSafely(_ path: String) -> String {
        if path == "/dev/null" { return path }
        return stripGitPrefix(path)
    }

    // MARK: - Hunk header

    struct ParsedHunkHeader {
        let header: String
        let oldStart: Int
        let oldCount: Int
        let newStart: Int
        let newCount: Int
        let section: String
    }

    static func parseHunkHeader(_ line: String) -> ParsedHunkHeader? {
        guard line.hasPrefix("@@ ") else { return nil }
        let body = line.dropFirst(3)
        guard let closing = body.range(of: " @@") else { return nil }
        let ranges = body[..<closing.lowerBound]
        let section = String(body[closing.upperBound...]).trimmingCharacters(in: .whitespaces)
        let parts = ranges.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].hasPrefix("-"), parts[1].hasPrefix("+") else { return nil }

        func parseRange(_ token: Substring) -> (start: Int, count: Int)? {
            let pieces = token.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            guard let first = pieces.first, let start = Int(first) else { return nil }
            let count = pieces.count > 1 ? Int(pieces[1]) : 1
            // Reject absurd/negative ranges so line-number arithmetic and
            // hunk headers can never overflow on malformed input.
            let maximumLineNumber = 1_000_000_000
            guard let count,
                  (0...maximumLineNumber).contains(start),
                  (0...maximumLineNumber).contains(count) else { return nil }
            return (start, count)
        }

        guard let old = parseRange(parts[0]), let new = parseRange(parts[1]) else { return nil }
        return ParsedHunkHeader(
            header: "@@ \(ranges) @@",
            oldStart: old.start,
            oldCount: old.count,
            newStart: new.start,
            newCount: new.count,
            section: section
        )
    }

    // MARK: - Git path unquoting

    /// Returns the raw token including quotes and the index just past the
    /// closing quote.
    static func readQuotedToken(_ string: String) -> (token: String, next: String.Index)? {
        guard string.hasPrefix("\"") else { return nil }
        var index = string.index(after: string.startIndex)
        var escaped = false
        while index < string.endIndex {
            let character = string[index]
            if escaped {
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                let token = String(string[string.startIndex...index])
                return (token, string.index(after: index))
            }
            index = string.index(after: index)
        }
        return nil
    }

    /// Git C-quotes paths when `core.quotePath=false` still cannot represent
    /// them (quotes, backslashes, control characters). Octal escapes encode raw
    /// UTF-8 bytes, so unescaping is done at byte level.
    static func unquoteGitPath(_ raw: String) -> String {
        guard raw.count >= 2, raw.hasPrefix("\""), raw.hasSuffix("\"") else { return raw }
        let characters = Array(raw.dropFirst().dropLast())
        var bytes: [UInt8] = []
        bytes.reserveCapacity(characters.count)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character != "\\" || index + 1 >= characters.count {
                bytes.append(contentsOf: String(character).utf8)
                index += 1
                continue
            }
            let escaped = characters[index + 1]
            switch escaped {
            case "a": bytes.append(0x07); index += 2
            case "b": bytes.append(0x08); index += 2
            case "f": bytes.append(0x0C); index += 2
            case "n": bytes.append(0x0A); index += 2
            case "r": bytes.append(0x0D); index += 2
            case "t": bytes.append(0x09); index += 2
            case "v": bytes.append(0x0B); index += 2
            case "\\": bytes.append(0x5C); index += 2
            case "\"": bytes.append(0x22); index += 2
            case "0", "1", "2", "3", "4", "5", "6", "7":
                var value = 0
                var cursor = index + 1
                var digits = 0
                while cursor < characters.count, digits < 3,
                      let digit = characters[cursor].wholeNumberValue, digit >= 0, digit <= 7 {
                    value = value * 8 + digit
                    cursor += 1
                    digits += 1
                }
                bytes.append(UInt8(value & 0xFF))
                index = cursor
            default:
                bytes.append(contentsOf: String(escaped).utf8)
                index += 2
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

// MARK: - Builders

private extension DiffParser {
    // Reference types so the parse loop mutates builders in place. Copying a
    // struct builder per diff line used to trigger copy-on-write of the whole
    // `lines` array for large commits (quadratic time on 50k-line diffs).
    final class FileBuilder {
        var oldPath = ""
        var newPath = ""
        var hunks: [DiffHunk] = []
        var isBinary = false
        var isNewFile = false
        var isDeletedFile = false
        var combined = false
        var oldMode: String?
        var newMode: String?

        init(diffLine: String) {
            let remainder = String(diffLine.dropFirst("diff --git ".count))
            if let paths = DiffParser.splitDiffGitPaths(remainder) {
                oldPath = paths.0
                newPath = paths.1
            }
        }

        init(combinedLine: String) {
            let marker = combinedLine.hasPrefix("diff --cc ") ? "diff --cc " : "diff --combined "
            let path = DiffParser.unquoteGitPath(String(combinedLine.dropFirst(marker.count)))
            oldPath = path
            newPath = path
            combined = true
        }

        func makeFileDiff(truncated: Bool = false) -> FileDiff? {
            guard !combined else { return nil }
            var old = oldPath
            var new = newPath
            if old == "/dev/null" { old = "" }
            if new == "/dev/null" { new = "" }
            if isNewFile && old.isEmpty { old = new }
            if isDeletedFile && new.isEmpty { new = old }
            if old.isEmpty { old = new }
            if new.isEmpty { new = old }
            guard !old.isEmpty, !new.isEmpty else { return nil }
            return FileDiff(
                oldPath: old,
                newPath: new,
                kind: isBinary ? .binary : .text,
                hunks: isBinary ? [] : hunks,
                isNewFile: isNewFile,
                isDeletedFile: isDeletedFile,
                oldMode: oldMode,
                newMode: newMode,
                isTruncated: truncated
            )
        }
    }

    final class HunkBuilder {
        let header: String
        let oldStart: Int
        let oldCount: Int
        let newStart: Int
        let newCount: Int
        let section: String
        var lines: [DiffLine] = []
        private var oldLine: Int
        private var newLine: Int
        private var oldConsumed = 0
        private var newConsumed = 0

        init(parsed: DiffParser.ParsedHunkHeader) {
            header = parsed.header
            oldStart = parsed.oldStart
            oldCount = parsed.oldCount
            newStart = parsed.newStart
            newCount = parsed.newCount
            section = parsed.section
            oldLine = parsed.oldStart
            newLine = parsed.newStart
        }

        var isComplete: Bool {
            oldConsumed == oldCount && newConsumed == newCount
        }

        func consume(_ rawLine: String) {
            guard let prefix = rawLine.first else { return }
            let text = String(rawLine.dropFirst())
            switch prefix {
            case " ":
                lines.append(DiffLine(kind: .context, text: text, oldLineNumber: oldLine, newLineNumber: newLine))
                oldLine += 1
                newLine += 1
                oldConsumed += 1
                newConsumed += 1
            case "+":
                lines.append(DiffLine(kind: .addition, text: text, oldLineNumber: nil, newLineNumber: newLine))
                newLine += 1
                newConsumed += 1
            case "-":
                lines.append(DiffLine(kind: .deletion, text: text, oldLineNumber: oldLine, newLineNumber: nil))
                oldLine += 1
                oldConsumed += 1
            default:
                break
            }
        }

        func markNoNewline() {
            guard let lastIndex = lines.indices.last else { return }
            let line = lines[lastIndex]
            lines[lastIndex] = DiffLine(
                kind: line.kind,
                text: line.text,
                oldLineNumber: line.oldLineNumber,
                newLineNumber: line.newLineNumber,
                hasNoNewlineAtEOF: true
            )
        }

        func build() -> DiffHunk {
            DiffHunk(
                header: header,
                oldStart: oldStart,
                oldCount: oldCount,
                newStart: newStart,
                newCount: newCount,
                section: section,
                lines: lines
            )
        }
    }
}
