import Foundation

/// Lightweight, dependency-free source declaration scanner used by the merge
/// review reference graph. It recognizes common method/type declarations across
/// the languages Knot reviews and maps changed lines to their enclosing
/// declaration without requiring a full compiler parser.
public enum SourceReferenceParser {
    public struct Declaration: Hashable, Sendable {
        public let name: String
        public let kind: MergeReferenceSymbol.Kind
        public let startLine: Int
        public let endLine: Int
        /// Normalized parameter list for methods (used to distinguish
        /// overloads of the same name in the same file).
        public let signature: String

        public init(
            name: String,
            kind: MergeReferenceSymbol.Kind,
            startLine: Int,
            endLine: Int,
            signature: String = ""
        ) {
            self.name = name
            self.kind = kind
            self.startLine = startLine
            self.endLine = endLine
            self.signature = signature
        }
    }

    public struct ParsedFile: Sendable {
        public let sanitizedLines: [String]
        public let declarations: [Declaration]
        private let enclosingIndex: [Int32]

        public init(sanitizedLines: [String], declarations: [Declaration]) {
            self.sanitizedLines = sanitizedLines
            self.declarations = declarations
            self.enclosingIndex = SourceReferenceParser.makeEnclosingIndex(
                lineCount: sanitizedLines.count,
                declarations: declarations
            )
        }

        /// Returns the innermost declaration covering `line` in O(1) using the
        /// precomputed per-line index built at parse time.
        public func enclosingDeclaration(line: Int) -> Declaration? {
            guard line >= 1, line <= enclosingIndex.count else { return nil }
            let index = Int(enclosingIndex[line - 1])
            guard index >= 0, index < declarations.count else { return nil }
            return declarations[index]
        }
    }

    // MARK: - Language classification

    private enum LanguageStyle: Hashable {
        case swift
        case kotlin
        case javaLike
        case javascript
        case go
        case rust
        case python
        case ruby
        case unparsed
    }

    private static let analyzableExtensions: Set<String> = [
        "swift",
        "m", "mm", "h", "c", "cc", "cpp", "cxx", "hpp", "hh",
        "java", "kt", "kts", "groovy", "scala", "js", "mjs", "cjs",
        "jsx", "ts", "tsx", "py", "pyi", "rb", "go", "rs", "cs",
        "dart", "php", "gradle", "vue", "svelte",
    ]

    /// Extensions whose files are included in code-reference searches. The
    /// set is intentionally narrower than every text file so documentation or
    /// config values do not create false call edges.
    public static func isAnalyzableFile(path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return analyzableExtensions.contains(ext)
    }

    private static func style(for path: String) -> LanguageStyle {
        switch (path as NSString).pathExtension.lowercased() {
        case "swift": return .swift
        case "kt", "kts": return .kotlin
        case "js", "mjs", "cjs", "jsx", "ts", "tsx", "vue", "svelte": return .javascript
        case "go": return .go
        case "rs": return .rust
        case "py", "pyi": return .python
        case "rb": return .ruby
        case "m", "mm", "h", "c", "cc", "cpp", "cxx", "hpp", "hh",
             "java", "groovy", "scala", "cs", "dart", "php", "gradle":
            return .javaLike
        default: return .unparsed
        }
    }

    // MARK: - Sanitizing

    private struct SanitizeState {
        var blockCommentDepth = 0
        var multilineDelimiter: String?
    }

    private struct SanitizeFlags {
        let usesHashComments: Bool
        let allowsNestedBlockComments: Bool
        let allowsTripleDouble: Bool
        let allowsTripleSingle: Bool
        let allowsBacktickMultiline: Bool
        let recognizesRegexLiterals: Bool

        init(style: LanguageStyle) {
            usesHashComments = style == .python || style == .ruby
            allowsNestedBlockComments = style == .swift || style == .kotlin || style == .rust
            allowsTripleDouble = style == .swift || style == .kotlin || style == .python
                || style == .javaLike || style == .rust
            allowsTripleSingle = style == .python
            allowsBacktickMultiline = style == .javascript || style == .go
            recognizesRegexLiterals = style == .javascript
        }
    }

    /// Removes string-literal content and comments while preserving line count
    /// and structural punctuation. Multiline strings (Swift/Java/Kotlin/Python
    /// triple quotes, JS/Go backticks), nested block comments and JS regex
    /// literals are tracked across lines so braces inside them are not counted.
    private static func sanitizedLines(text: String, path: String) -> [String] {
        let style = style(for: path)
        let flags = SanitizeFlags(style: style)
        let rawLines = text.components(separatedBy: "\n")
        var state = SanitizeState()
        var result: [String] = []
        result.reserveCapacity(rawLines.count)
        for raw in rawLines {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            result.append(sanitize(line: line, flags: flags, state: &state))
        }
        return result
    }

    private static func matchesDelimiter(
        _ delimiter: String,
        in chars: [Character],
        at index: Int
    ) -> Bool {
        let delimiterChars = Array(delimiter)
        guard index + delimiterChars.count <= chars.count else { return false }
        for offset in 0..<delimiterChars.count where chars[index + offset] != delimiterChars[offset] {
            return false
        }
        return true
    }

    private static func isTripleQuote(
        _ quote: Character,
        in chars: [Character],
        at index: Int
    ) -> Bool {
        guard index + 2 < chars.count else { return false }
        return chars[index] == quote && chars[index + 1] == quote && chars[index + 2] == quote
    }

    private static func sanitize(
        line: String,
        flags: SanitizeFlags,
        state: inout SanitizeState
    ) -> String {
        let chars = Array(line)
        guard !chars.isEmpty else { return "" }
        var output = ""
        output.reserveCapacity(chars.count)
        var index = 0
        while index < chars.count {
            let character = chars[index]
            let next = index + 1 < chars.count ? chars[index + 1] : nil

            if state.blockCommentDepth > 0 {
                if character == "/", next == "*", flags.allowsNestedBlockComments {
                    state.blockCommentDepth += 1
                    output.append("  ")
                    index += 2
                } else if character == "*", next == "/" {
                    state.blockCommentDepth -= 1
                    output.append("  ")
                    index += 2
                } else {
                    output.append(" ")
                    index += 1
                }
                continue
            }

            if let delimiter = state.multilineDelimiter {
                if matchesDelimiter(delimiter, in: chars, at: index) {
                    output.append(String(repeating: " ", count: delimiter.count))
                    index += delimiter.count
                    state.multilineDelimiter = nil
                    continue
                }
                if delimiter.first == "\"", character == "\\", index + 1 < chars.count {
                    output.append("  ")
                    index += 2
                    continue
                }
                output.append(" ")
                index += 1
                continue
            }

            if flags.usesHashComments, character == "#" {
                break
            }
            if character == "/", next == "/" {
                break
            }
            if character == "/", next == "*" {
                state.blockCommentDepth = 1
                output.append("  ")
                index += 2
                continue
            }
            if flags.allowsTripleDouble, isTripleQuote("\"", in: chars, at: index) {
                state.multilineDelimiter = String(repeating: "\"", count: 3)
                output.append("   ")
                index += 3
                continue
            }
            if flags.allowsTripleSingle, isTripleQuote("'", in: chars, at: index) {
                state.multilineDelimiter = String(repeating: "'", count: 3)
                output.append("   ")
                index += 3
                continue
            }
            if flags.allowsBacktickMultiline, character == "`" {
                state.multilineDelimiter = "`"
                output.append(" ")
                index += 1
                continue
            }
            if flags.recognizesRegexLiterals, character == "/",
               isRegexLiteralStart(output),
               let closing = consumeRegexLiteral(in: chars, after: index) {
                output.append(String(repeating: " ", count: closing - index + 1))
                index = closing + 1
                continue
            }
            if character == "\"", character == "'", character == "`" {
                let quote = character
                output.append(" ")
                index += 1
                var escaped = false
                while index < chars.count {
                    let current = chars[index]
                    output.append(" ")
                    index += 1
                    if escaped {
                        escaped = false
                    } else if current == "\\" {
                        escaped = true
                    } else if current == quote {
                        break
                    }
                }
                continue
            }
            output.append(character)
            index += 1
        }
        return output
    }

    private static func isRegexLiteralStart(_ output: String) -> Bool {
        guard let last = output.last(where: { !$0.isWhitespace }) else { return true }
        if "=(:,![&|?{};+-*%^~<>".contains(last) { return true }
        let trimmed = output.trimmingCharacters(in: .whitespaces)
        return trimmed.hasSuffix("return") || trimmed.hasSuffix("case") || trimmed.hasSuffix("typeof")
    }

    /// Returns the index of the closing `/` if a regex literal starting after
    /// `start` closes on this line; nil for division-looking slashes.
    private static func consumeRegexLiteral(in chars: [Character], after start: Int) -> Int? {
        var index = start + 1
        var escaped = false
        var inCharacterClass = false
        while index < chars.count {
            let character = chars[index]
            if escaped {
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "[" {
                inCharacterClass = true
            } else if character == "]" {
                inCharacterClass = false
            } else if character == "/", !inCharacterClass {
                return index
            }
            index += 1
        }
        return nil
    }

    // MARK: - Public API

    public static func parseFile(text: String, path: String) -> ParsedFile {
        let style = style(for: path)
        let lines = sanitizedLines(text: text, path: path)
        guard style != .unparsed else {
            return ParsedFile(sanitizedLines: lines, declarations: [])
        }
        let candidates: [(line: Int, name: String, kind: MergeReferenceSymbol.Kind)] = lines.enumerated().compactMap { index, line in
            guard let candidate = candidate(on: line, style: style) else { return nil }
            return (index + 1, candidate.name, candidate.kind)
        }
        guard !candidates.isEmpty else {
            return ParsedFile(sanitizedLines: lines, declarations: [])
        }
        var declarations: [Declaration] = []
        declarations.reserveCapacity(candidates.count)
        for candidate in candidates {
            let start = candidate.line
            guard start >= 1, start <= lines.count else { continue }
            let end: Int
            switch style {
            case .python, .ruby:
                end = indentationBlockEnd(
                    startLine: start,
                    lines: lines
                )
            case .unparsed:
                end = start
            default:
                end = braceBlockEnd(
                    startLine: start,
                    lines: lines,
                    style: style
                )
            }
            let signature = candidate.kind == .method
                ? signatureFragment(line: lines[start - 1], name: candidate.name)
                : ""
            declarations.append(
                Declaration(
                    name: candidate.name,
                    kind: candidate.kind,
                    startLine: start,
                    endLine: max(start, end),
                    signature: signature
                )
            )
        }
        return ParsedFile(sanitizedLines: lines, declarations: declarations)
    }

    /// Returns the innermost declaration covering `line` (smallest range, then
    /// highest specificity: method before type). Allocation-free single pass;
    /// `ParsedFile.enclosingDeclaration(line:)` uses a precomputed O(1) index.
    public static func enclosingDeclaration(
        line: Int,
        declarations: [Declaration]
    ) -> Declaration? {
        var best: Declaration?
        var bestSpan = Int.max
        for declaration in declarations
        where declaration.startLine <= line && line <= declaration.endLine {
            let span = declaration.endLine - declaration.startLine
            if span < bestSpan
                || (span == bestSpan
                    && declaration.kind.specificity > (best?.kind.specificity ?? -1)) {
                best = declaration
                bestSpan = span
            }
        }
        return best
    }

    private static func makeEnclosingIndex(
        lineCount: Int,
        declarations: [Declaration]
    ) -> [Int32] {
        guard lineCount > 0, !declarations.isEmpty else { return [] }
        var index = [Int32](repeating: -1, count: lineCount)
        for (declarationIndex, declaration) in declarations.enumerated() {
            let start = max(declaration.startLine - 1, 0)
            let end = min(declaration.endLine - 1, lineCount - 1)
            guard start <= end else { continue }
            for line in start...end {
                let existing = Int(index[line])
                if existing < 0 {
                    index[line] = Int32(declarationIndex)
                    continue
                }
                let current = declarations[existing]
                let span = declaration.endLine - declaration.startLine
                let currentSpan = current.endLine - current.startLine
                if span < currentSpan
                    || (span == currentSpan
                        && declaration.kind.specificity > current.kind.specificity) {
                    index[line] = Int32(declarationIndex)
                }
            }
        }
        return index
    }

    private static func signatureFragment(line: String, name: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let nameRange = trimmed.range(of: name) else { return "" }
        var cursor = nameRange.upperBound
        while cursor < trimmed.endIndex {
            let character = trimmed[cursor]
            if character == "(" { break }
            if character == "{" || character == "=" || character == ":" { return "" }
            cursor = trimmed.index(after: cursor)
        }
        guard cursor < trimmed.endIndex, trimmed[cursor] == "(" else { return "" }
        var depth = 0
        var fragment = ""
        var current = cursor
        while current < trimmed.endIndex {
            let character = trimmed[current]
            fragment.append(character)
            if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
                if depth == 0 { break }
            }
            current = trimmed.index(after: current)
        }
        guard depth == 0 else { return "" }
        return fragment.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Identifier tokens on a sanitized source line (`$` is valid in JS/TS).
    public static func identifiers(in line: String) -> Set<String> {
        var result = Set<String>()
        var token = ""
        func flush() {
            if !token.isEmpty {
                result.insert(token)
                token = ""
            }
        }
        for character in line {
            if character.isLetter || character.isNumber || character == "_" || character == "$" {
                token.append(character)
            } else {
                flush()
            }
        }
        flush()
        return result
    }

    // MARK: - Declaration detection

    private struct CandidatePattern {
        let regex: NSRegularExpression
        let kind: MergeReferenceSymbol.Kind
    }

    private static let nonDeclarationKeywords: Set<String> = [
        "if", "else", "for", "while", "switch", "case", "catch", "return",
        "new", "throw", "throws", "do", "try", "guard", "defer", "repeat",
        "sizeof", "typeof", "nameof", "await", "yield", "using", "lock",
        "function", "func", "fun", "def", "class", "struct", "enum",
        "interface", "protocol", "extension", "actor", "impl", "fn",
        "type", "namespace", "object", "record", "trait", "module",
    ]

    private static func declarationPatterns(for style: LanguageStyle) -> [CandidatePattern] {
        patternCache[style] ?? []
    }

    private static let patternCache: [LanguageStyle: [CandidatePattern]] = {
        var cache: [LanguageStyle: [CandidatePattern]] = [:]
        cache[.swift] = compile([
            (#"(?:^|\s)func\s+([A-Za-z_][A-Za-z0-9_]*)\s*[<(]"#, .method),
            (#"^\s*(?:(?:public|private|fileprivate|internal|open|convenience|required|override|static|class|final|mutating|nonmutating)\s+)*(init)[?!]?\s*\("#, .method),
            (#"^\s*(?:(?:public|private|fileprivate|internal|open|override|static|class|final)\s+)*(deinit)\s*\{"#, .method),
            (#"(?:^|\s)(?:class|struct|enum|protocol|extension|actor)\s+([A-Za-z_][A-Za-z0-9_]*)"#, .type),
        ])
        cache[.kotlin] = compile([
            (#"(?:^|\s)fun\s+(?:<[^>]*>\s*)?(?:[A-Za-z_][\w.]*\.)?([A-Za-z_][A-Za-z0-9_]*)\s*[<(]"#, .method),
            (#"(?:^|\s)(?:class|interface|object|enum|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)"#, .type),
        ])
        cache[.javascript] = compile([
            (#"(?:^|\s)(?:async\s+)?function\s*\*?\s*([A-Za-z_$][A-Za-z0-9_$]*)\s*\("#, .method),
            (#"(?:^|\s)(?:const|let|var)\s+([A-Za-z_$][A-Za-z0-9_$]*)\s*(?::[^=]+)?=\s*(?:async\s*)?(?:\([^)]*\)|[A-Za-z_$][A-Za-z0-9_$]*)\s*=>"#, .method),
            (#"^\s*(?:(?:public|private|protected|static|async|get|set|readonly|override)\s+)*([A-Za-z_$][A-Za-z0-9_$]*)\s*\([^)]*\)\s*(?::\s*[^{]+)?\{\s*$"#, .method),
            (#"(?:^|\s)(?:class|interface|type|enum|namespace)\s+([A-Za-z_$][A-Za-z0-9_$]*)"#, .type),
        ])
        cache[.go] = compile([
            (#"(?:^|\s)func\s+(?:\([^)]*\)\s*)?([A-Za-z_][A-Za-z0-9_]*)\s*[<(]"#, .method),
            (#"(?:^|\s)type\s+([A-Za-z_][A-Za-z0-9_]*)\s+(?:struct|interface|[A-Za-z_])"#, .type),
        ])
        cache[.rust] = compile([
            (#"(?:^|\s)(?:pub(?:\([^)]*\))?\s+)?(?:async\s+)?(?:unsafe\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)\s*[<(]"#, .method),
            (#"(?:^|\s)(?:pub(?:\([^)]*\))?\s+)?(?:struct|enum|trait|union|impl)\s+([A-Za-z_][A-Za-z0-9_]*)"#, .type),
        ])
        cache[.python] = compile([
            (#"^\s*(?:async\s+)?def\s+([A-Za-z_][A-Za-z0-9_]*)\s*\("#, .method),
            (#"^\s*class\s+([A-Za-z_][A-Za-z0-9_]*)"#, .type),
        ])
        cache[.ruby] = compile([
            (#"^\s*def\s+(?:self\.)?([A-Za-z_][A-Za-z0-9_]*[!?=]?)\b"#, .method),
            (#"^\s*(?:class|module)\s+(?:[A-Za-z_][A-Za-z0-9_]*::)?([A-Za-z_][A-Za-z0-9_]*)"#, .type),
        ])
        cache[.javaLike] = compile([
            (#"^\s*(?:(?:public|private|protected|internal|static|final|abstract|synchronized|native|default|override|async|open|sealed|virtual|extern|inline|const|unsafe|explicit)\s+)*(?:<[^>]+>\s*)?(?:[A-Za-z_][\w<>\[\],.?]*(?:\s*<[^>]*>)?\s+)+([A-Za-z_$][\w$]*)\s*\([^;]*\)\s*(?:const\s*)?(?:throws\s+[^{]+)?(?::\s*[^{]+)?\{\s*$"#, .method),
            (#"^\s*(?:(?:public|private|protected|internal)\s+)?([A-Z][A-Za-z0-9_]*)\s*\([^;]*\)\s*(?:throws\s+[^{]+)?\{\s*$"#, .method),
            (#"^\s*(?:(?:public|private|protected|internal|static|final|abstract|synchronized|native|default|override|async|open|sealed|virtual|extern|inline|const|unsafe)\s+)+(?:<[^>]+>\s*)?(?:[A-Za-z_][\w<>\[\],.?]*(?:\s*<[^>]*>)?\s+)*([A-Za-z_$][\w$]*)\s*\([^;]*\)\s*(?:const\s*)?(?:throws\s+[^{]+)?(?::\s*[^{]+)?\s*$"#, .method),
            (#"(?:^|\s)(?:class|interface|enum|record|struct|protocol|trait|union|object|extension)\s+([A-Za-z_$][A-Za-z0-9_$]*)"#, .type),
        ])
        cache[.unparsed] = []
        return cache
    }()

    private static func compile(
        _ entries: [(String, MergeReferenceSymbol.Kind)]
    ) -> [CandidatePattern] {
        entries.compactMap { pattern, kind in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
                return nil
            }
            return CandidatePattern(regex: regex, kind: kind)
        }
    }

    private static func candidate(
        on line: String,
        style: LanguageStyle
    ) -> (name: String, kind: MergeReferenceSymbol.Kind)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var foundType: (String, MergeReferenceSymbol.Kind)?
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        for pattern in declarationPatterns(for: style) {
            guard let match = pattern.regex.firstMatch(in: line, range: nsRange),
                  match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: line) else {
                continue
            }
            let name = String(line[range])
            guard !name.isEmpty,
                  !nonDeclarationKeywords.contains(name.lowercased()) else {
                continue
            }
            if pattern.kind == .method {
                return (name, .method)
            }
            if foundType == nil {
                foundType = (name, .type)
            }
        }
        return foundType
    }

    // MARK: - Block ranges

    private static func indentationWidth(_ line: String) -> Int {
        var width = 0
        for character in line {
            if character == " " {
                width += 1
            } else if character == "\t" {
                width += 4
            } else {
                break
            }
        }
        return width
    }

    private static func indentationBlockEnd(
        startLine: Int,
        lines: [String]
    ) -> Int {
        let startIndex = startLine - 1
        guard startIndex < lines.count else { return startLine }
        let startIndent = indentationWidth(lines[startIndex])
        var end = startLine
        var index = startLine
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                index += 1
                continue
            }
            let indent = indentationWidth(line)
            if indent <= startIndent {
                break
            }
            end = index + 1
            index += 1
        }
        return end
    }

    private static func braceBlockEnd(
        startLine: Int,
        lines: [String],
        style: LanguageStyle
    ) -> Int {
        let startIndex = startLine - 1
        guard startIndex < lines.count else { return startLine }
        var openLine: Int?
        // Find the opening brace. Most declarations put it on the same line;
        // allow a few following lines for wrapped signatures, but stop if
        // another declaration begins first or the signature ends with `;`.
        let searchEnd = min(lines.count, startIndex + 5)
        var search = startIndex
        while search < searchEnd {
            let line = lines[search]
            if search > startIndex {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    search += 1
                    continue
                }
                if candidate(on: line, style: style) != nil {
                    break
                }
            }
            if line.contains("{") {
                openLine = search
                break
            }
            if line.contains(";") {
                break
            }
            search += 1
        }
        guard let openLine else {
            // Bodyless declaration (protocol/interface requirement): the
            // changed declaration line itself is the whole range.
            return startLine
        }
        var depth = 0
        var sawOpen = false
        var lineIndex = openLine
        while lineIndex < lines.count {
            let line = lines[lineIndex]
            for character in line {
                if character == "{" {
                    depth += 1
                    sawOpen = true
                } else if character == "}" {
                    depth -= 1
                    if sawOpen, depth <= 0 {
                        return lineIndex + 1
                    }
                }
            }
            if !sawOpen, lineIndex > openLine { break }
            lineIndex += 1
        }
        return sawOpen ? lines.count : startLine
    }
}
