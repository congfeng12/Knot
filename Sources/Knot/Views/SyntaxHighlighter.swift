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
    // Sampled from Nimble 0.0.49's diff rendering, with a brighter dark-mode
    // variant so code stays readable on the dark diff background.
    static let keywordColor = adaptive(0xC855A6, 0xFF7AC6)
    static let numberColor = adaptive(0xB0733C, 0xE0A46A)
    static let stringColor = adaptive(0xC04A3F, 0xFF8A7A)
    static let typeColor = adaptive(0x1B72FC, 0x6FA8FF)
    static let commentColor = adaptive(0x878B91, 0x8E9299)
    static let baseColor = adaptive(0x272A2F, 0xF2F2F7)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        }
    }

    private static let numberRegex = try? NSRegularExpression(
        pattern: #"\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#
    )
    private static let typeRegex = try? NSRegularExpression(
        pattern: #"\b[A-Z][A-Za-z0-9_]*\b"#
    )
    private static let stringRegex = try? NSRegularExpression(
        pattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#
    )

    /// Compiled once per language instead of once per rendered line.
    private static let keywordRegexes: [SyntaxLanguage: NSRegularExpression] = {
        var compiled: [SyntaxLanguage: NSRegularExpression] = [:]
        for language in [
            SyntaxLanguage.swift, .java, .kotlin, .javascript, .typescript,
            .python, .ruby, .go, .rust, .cFamily, .shell,
        ] {
            let keywords = language.keywords
            guard !keywords.isEmpty else { continue }
            let escaped = keywords
                .sorted()
                .map(NSRegularExpression.escapedPattern(for:))
                .joined(separator: "|")
            if let regex = try? NSRegularExpression(pattern: "\\b(?:\(escaped))\\b") {
                compiled[language] = regex
            }
        }
        return compiled
    }()

    /// Bounded per-line highlight cache. Colors are adaptive `NSColor`s, so a
    /// cached string still resolves correctly when the system appearance changes.
    private static let cache: NSCache<NSString, NSAttributedString> = {
        let cache = NSCache<NSString, NSAttributedString>()
        cache.countLimit = 4096
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    /// Highlights one line of code. Comments consume the remainder of the line,
    /// so strings/keywords inside them stay muted.
    static func highlighted(
        _ text: String,
        language: SyntaxLanguage,
        enabled: Bool = true,
        appearance: String = ""
    ) -> AttributedString {
        guard enabled, language != .plain, !text.isEmpty else {
            return AttributedString(styledPlain(text))
        }

        let cacheKey = "\(language.rawValue)\u{0}\(appearance)\u{0}\(text)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return AttributedString(cached)
        }

        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let result = NSMutableAttributedString(
            string: text,
            attributes: [.foregroundColor: baseColor]
        )

        var reserved = IndexSet()
        let stringMatches = stringRegex?.matches(in: text, range: fullRange) ?? []
        let stringRanges = stringMatches.map(\.range)

        // Find the first comment prefix that is not inside a string literal.
        // This avoids treating `https://` in a string as a line comment.
        var commentRange: NSRange?
        for prefix in language.lineCommentPrefixes {
            var searchStart = 0
            while searchStart < ns.length {
                let candidate = ns.range(
                    of: prefix,
                    options: [],
                    range: NSRange(location: searchStart, length: ns.length - searchStart)
                )
                guard candidate.location != NSNotFound else { break }
                let insideString = stringRanges.contains {
                    NSLocationInRange(candidate.location, $0)
                }
                if !insideString {
                    commentRange = NSRange(
                        location: candidate.location,
                        length: ns.length - candidate.location
                    )
                    break
                }
                searchStart = candidate.location + max(candidate.length, 1)
            }
            if commentRange != nil { break }
        }

        if let commentRange {
            result.addAttribute(
                .foregroundColor,
                value: commentColor,
                range: commentRange
            )
            reserved.insert(integersIn: commentRange.location..<(commentRange.location + commentRange.length))
        }

        // Strings outside comments.
        for match in stringMatches where !reserved.intersects(
            integersIn: match.range.location..<(match.range.location + match.range.length)
        ) {
            result.addAttribute(.foregroundColor, value: stringColor, range: match.range)
            reserved.insert(integersIn: match.range.location..<(match.range.location + match.range.length))
        }

        // Numbers outside comments/strings.
        for match in numberRegex?.matches(in: text, range: fullRange) ?? [] {
            guard !reserved.intersects(
                integersIn: match.range.location..<(match.range.location + match.range.length)
            ) else { continue }
            result.addAttribute(.foregroundColor, value: numberColor, range: match.range)
            reserved.insert(integersIn: match.range.location..<(match.range.location + match.range.length))
        }

        // Keywords via a word-boundary regex over UTF-16 ranges. The old scalar
        // index scan passed scalar offsets to NSString, which breaks on emoji
        // and other surrogate pairs.
        let keywords = language.keywords
        if !keywords.isEmpty, let keywordRegex = keywordRegexes[language] {
            for match in keywordRegex.matches(in: text, range: fullRange) {
                guard !reserved.intersects(
                    integersIn: match.range.location..<(match.range.location + match.range.length)
                ) else { continue }
                result.addAttribute(.foregroundColor, value: keywordColor, range: match.range)
                reserved.insert(integersIn: match.range.location..<(match.range.location + match.range.length))
            }
        }

        // Capitalised type names (only outside comments/strings/keywords).
        for match in typeRegex?.matches(in: text, range: fullRange) ?? [] {
            guard !reserved.intersects(
                integersIn: match.range.location..<(match.range.location + match.range.length)
            ) else { continue }
            let word = ns.substring(with: match.range)
            guard !language.keywords.contains(word) else { continue }
            result.addAttribute(.foregroundColor, value: typeColor, range: match.range)
        }

        let immutable = NSAttributedString(attributedString: result)
        cache.setObject(immutable, forKey: cacheKey, cost: text.utf8.count)
        return AttributedString(immutable)
    }

    private static func styledPlain(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.foregroundColor: baseColor])
    }
}
