import AppKit
import SwiftUI

/// Lightweight, dependency-free syntax highlighting for the diff pane.
///
/// Mimics the small palette Nimble 0.0.49 uses in its diffs (pink keywords,
/// orange numbers, muted comments, blue types) without pulling in a full
/// highlighting engine. Only the styles that appear in diff-sized snippets are
/// produced, and unknown file types fall back to plain text.
enum SyntaxLanguage: String {
    case swift
    case java
    case kotlin
    case javascript
    case typescript
    case python
    case ruby
    case go
    case rust
    case cFamily
    case shell
    case plain

    init(pathExtension: String?) {
        switch pathExtension?.lowercased() {
        case "swift": self = .swift
        case "java": self = .java
        case "kt", "kts": self = .kotlin
        case "js", "mjs", "cjs", "jsx": self = .javascript
        case "ts", "tsx": self = .typescript
        case "py", "pyi": self = .python
        case "rb": self = .ruby
        case "go": self = .go
        case "rs": self = .rust
        case "c", "h", "cc", "cpp", "hpp", "m", "mm": self = .cFamily
        case "sh", "bash", "zsh", "fish": self = .shell
        default: self = .plain
        }
    }

    var keywords: Set<String> {
        switch self {
        case .swift:
            return [
                "actor", "any", "as", "associatedtype", "async", "await", "break", "case",
                "catch", "class", "continue", "convenience", "default", "defer", "deinit",
                "do", "dynamic", "else", "enum", "extension", "fallthrough", "false",
                "fileprivate", "final", "for", "func", "guard", "if", "import", "in",
                "indirect", "init", "inout", "internal", "is", "lazy", "let", "mutating",
                "nil", "nonmutating", "open", "operator", "optional", "override", "private",
                "protocol", "public", "repeat", "required", "rethrows", "return", "self",
                "some", "static", "struct", "subscript", "super", "switch", "throw",
                "throws", "true", "try", "typealias", "unowned", "var", "weak", "where",
                "while", "willSet", "didSet",
            ]
        case .java, .kotlin:
            return [
                "abstract", "assert", "boolean", "break", "byte", "case", "catch", "char",
                "class", "const", "continue", "default", "do", "double", "else", "enum",
                "extends", "false", "final", "finally", "float", "for", "fun", "if",
                "implements", "import", "instanceof", "int", "interface", "internal",
                "long", "new", "null", "object", "override", "package", "private",
                "protected", "public", "return", "sealed", "short", "static", "super",
                "switch", "this", "throw", "throws", "true", "try", "val", "var", "void",
                "when", "while",
            ]
        case .javascript, .typescript:
            return [
                "async", "await", "break", "case", "catch", "class", "const", "continue",
                "debugger", "default", "delete", "do", "else", "enum", "export", "extends",
                "false", "finally", "for", "from", "function", "if", "implements", "import",
                "in", "instanceof", "interface", "let", "new", "null", "of", "package",
                "private", "protected", "public", "return", "static", "super", "switch",
                "this", "throw", "true", "try", "type", "typeof", "undefined", "var",
                "void", "while", "yield",
            ]
        case .python:
            return [
                "and", "as", "assert", "async", "await", "break", "class", "continue",
                "def", "del", "elif", "else", "except", "False", "finally", "for", "from",
                "global", "if", "import", "in", "is", "lambda", "None", "nonlocal", "not",
                "or", "pass", "raise", "return", "True", "try", "while", "with", "yield",
            ]
        case .ruby:
            return [
                "alias", "and", "begin", "break", "case", "class", "def", "defined", "do",
                "else", "elsif", "end", "ensure", "false", "for", "if", "in", "module",
                "next", "nil", "not", "or", "redo", "rescue", "retry", "return", "self",
                "super", "then", "true", "undef", "unless", "until", "when", "while", "yield",
            ]
        case .go:
            return [
                "break", "case", "chan", "const", "continue", "default", "defer", "else",
                "fallthrough", "false", "for", "func", "go", "goto", "if", "import",
                "interface", "map", "nil", "package", "range", "return", "select", "struct",
                "switch", "true", "type", "var",
            ]
        case .rust:
            return [
                "as", "async", "await", "break", "const", "continue", "crate", "dyn",
                "else", "enum", "extern", "false", "fn", "for", "if", "impl", "in", "let",
                "loop", "match", "mod", "move", "mut", "pub", "ref", "return", "self",
                "static", "struct", "super", "trait", "true", "type", "unsafe", "use",
                "where", "while",
            ]
        case .cFamily:
            return [
                "auto", "bool", "break", "case", "catch", "char", "class", "const",
                "constexpr", "continue", "default", "delete", "do", "double", "else",
                "enum", "explicit", "extern", "false", "float", "for", "friend", "goto",
                "if", "inline", "int", "long", "namespace", "new", "nullptr", "operator",
                "private", "protected", "public", "return", "short", "signed", "sizeof",
                "static", "struct", "switch", "template", "this", "throw", "true", "try",
                "typedef", "typename", "union", "unsigned", "using", "virtual", "void",
                "volatile", "while",
            ]
        case .shell:
            return [
                "case", "do", "done", "elif", "else", "esac", "fi", "for", "function",
                "if", "in", "select", "then", "time", "until", "while",
            ]
        case .plain:
            return []
        }
    }

    /// Line-comment prefixes for the language (`//`, `#`, `--`).
    var lineCommentPrefixes: [String] {
        switch self {
        case .python, .shell, .ruby: return ["#"]
        case .plain: return []
        default: return ["//"]
        }
    }
}

enum SyntaxHighlighter {
    // Sampled from Nimble 0.0.49's diff rendering.
    static let keywordColor = Color(hex: 0xC855A6)
    static let numberColor = Color(hex: 0xB0733C)
    static let stringColor = Color(hex: 0xC04A3F)
    static let typeColor = Color(hex: 0x1B72FC)
    static let commentColor = Color(hex: 0x878B91)
    static let baseColor = Color(hex: 0x272A2F)

    private static let numberRegex = try! NSRegularExpression(pattern: #"\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#)
    private static let typeRegex = try! NSRegularExpression(pattern: #"\b[A-Z][A-Za-z0-9_]*\b"#)
    private static let stringRegex = try! NSRegularExpression(pattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#)

    /// Highlights one line of code. Comments consume the remainder of the line,
    /// so strings/keywords inside them stay muted.
    static func highlighted(_ text: String, language: SyntaxLanguage, enabled: Bool = true) -> AttributedString {
        guard enabled, language != .plain, !text.isEmpty else {
            return AttributedString(styledPlain(text))
        }

        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let result = NSMutableAttributedString(
            string: text,
            attributes: [.foregroundColor: NSColor(SyntaxHighlighter.baseColor)]
        )

        var reserved = IndexSet()

        // Comments first: everything after the prefix is muted.
        for prefix in language.lineCommentPrefixes {
            let range = ns.range(of: prefix)
            if range.location != NSNotFound {
                let commentRange = NSRange(location: range.location, length: ns.length - range.location)
                result.addAttribute(.foregroundColor, value: NSColor(commentColor), range: commentRange)
                reserved.insert(integersIn: commentRange.location..<(commentRange.location + commentRange.length))
                break
            }
        }

        // Strings.
        for match in stringRegex.matches(in: text, range: fullRange) {
            guard !reserved.intersects(integersIn: match.range.location..<(match.range.location + match.range.length)) else { continue }
            result.addAttribute(.foregroundColor, value: NSColor(stringColor), range: match.range)
            reserved.insert(integersIn: match.range.location..<(match.range.location + match.range.length))
        }

        // Numbers.
        for match in numberRegex.matches(in: text, range: fullRange) {
            guard !reserved.intersects(integersIn: match.range.location..<(match.range.location + match.range.length)) else { continue }
            result.addAttribute(.foregroundColor, value: NSColor(numberColor), range: match.range)
            reserved.insert(integersIn: match.range.location..<(match.range.location + match.range.length))
        }

        // Keywords (word-boundary scan so Swift `let` etc. are cheap to match).
        let keywords = language.keywords
        if !keywords.isEmpty {
            var index = 0
            let scalars = Array(text.unicodeScalars)
            let isWord: (Unicode.Scalar) -> Bool = { scalar in
                CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
            }
            while index < scalars.count {
                guard isWord(scalars[index]) else { index += 1; continue }
                let start = index
                while index < scalars.count, isWord(scalars[index]) { index += 1 }
                let word = String(String.UnicodeScalarView(scalars[start..<index]))
                guard keywords.contains(word) else { continue }
                let nsRange = ns.range(of: word, options: [], range: NSRange(location: start, length: index - start))
                let range = nsRange.location == NSNotFound
                    ? NSRange(location: start, length: index - start)
                    : nsRange
                guard !reserved.intersects(integersIn: range.location..<(range.location + range.length)) else { continue }
                result.addAttribute(.foregroundColor, value: NSColor(keywordColor), range: range)
            }
        }

        // Capitalised type names (only outside comments/strings/keywords).
        for match in typeRegex.matches(in: text, range: fullRange) {
            guard !reserved.intersects(integersIn: match.range.location..<(match.range.location + match.range.length)) else { continue }
            let word = ns.substring(with: match.range)
            guard !language.keywords.contains(word) else { continue }
            result.addAttribute(.foregroundColor, value: NSColor(typeColor), range: match.range)
        }

        return AttributedString(result)
    }

    private static func styledPlain(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.foregroundColor: NSColor(baseColor)])
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
