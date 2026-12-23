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
    case csharp
    case json
    case yaml
    case markup
    case css
    case sql
    case php
    case dart
    case scala
    case lua
    case shell
    case plain

    init(pathExtension: String?) {
        switch pathExtension?.lowercased() {
        case "swift": self = .swift
        case "java": self = .java
        case "kt", "kts": self = .kotlin
        case "js", "mjs", "cjs", "jsx", "vue", "svelte": self = .javascript
        case "ts", "tsx": self = .typescript
        case "py", "pyi": self = .python
        case "rb": self = .ruby
        case "go": self = .go
        case "rs": self = .rust
        case "c", "h", "cc", "cpp", "hpp", "m", "mm": self = .cFamily
        case "cs": self = .csharp
        case "json", "jsonc", "json5": self = .json
        case "yaml", "yml": self = .yaml
        case "xml", "html", "htm", "xhtml", "svg", "plist", "storyboard", "xib":
            self = .markup
        case "css", "scss", "sass", "less": self = .css
        case "sql": self = .sql
        case "php": self = .php
        case "dart": self = .dart
        case "scala", "sc": self = .scala
        case "lua": self = .lua
        case "gradle": self = .kotlin
        case "sh", "bash", "zsh", "fish": self = .shell
        default: self = .plain
        }
    }

    /// Maps fenced code-block language names (e.g. ```swift) to the same
    /// lightweight highlighter used by the diff panes.
    init(fenceLanguage: String?) {
        let normalized = fenceLanguage?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        switch normalized {
        case "swift": self = .swift
        case "java": self = .java
        case "kotlin", "kt": self = .kotlin
        case "js", "javascript", "jsx", "node": self = .javascript
        case "ts", "typescript", "tsx": self = .typescript
        case "py", "python": self = .python
        case "rb", "ruby": self = .ruby
        case "go", "golang": self = .go
        case "rs", "rust": self = .rust
        case "c", "h", "cpp", "c++", "cc", "cxx", "objc", "objective-c":
            self = .cFamily
        case "cs", "csharp", "c#": self = .csharp
        case "json", "jsonc": self = .json
        case "yaml", "yml": self = .yaml
        case "xml", "html", "xhtml", "svg", "markup": self = .markup
        case "css", "scss", "sass", "less": self = .css
        case "sql": self = .sql
        case "php": self = .php
        case "dart": self = .dart
        case "scala": self = .scala
        case "lua": self = .lua
        case "sh", "bash", "zsh", "shell", "console": self = .shell
        default: self = .plain
        }
    }

    /// SQL 等语言的关键字不区分大小写。
    var caseInsensitiveKeywords: Bool {
        self == .sql
    }

    func isKeyword(_ word: String) -> Bool {
        self.caseInsensitiveKeywords
            ? keywords.contains(word.lowercased())
            : keywords.contains(word)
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
        case .csharp:
            return [
                "abstract", "and", "as", "async", "await", "base", "bool", "break", "byte",
                "case", "catch", "char", "checked", "class", "const", "continue", "decimal",
                "default", "delegate", "do", "double", "dynamic", "else", "enum", "event",
                "explicit", "extern", "false", "finally", "fixed", "float", "for", "foreach",
                "get", "goto", "if", "implicit", "in", "init", "int", "interface", "internal",
                "is", "lock", "long", "nameof", "namespace", "new", "not", "null", "object",
                "operator", "or", "out", "override", "params", "partial", "private",
                "protected", "public", "readonly", "record", "ref", "required", "return",
                "sbyte", "sealed", "set", "short", "sizeof", "stackalloc", "static", "string",
                "struct", "switch", "this", "throw", "true", "try", "typeof", "uint", "ulong",
                "unchecked", "unsafe", "ushort", "using", "value", "var", "virtual", "void",
                "volatile", "when", "where", "while", "with", "yield",
            ]
        case .json:
            return ["false", "null", "true"]
        case .yaml:
            return ["false", "no", "null", "off", "on", "true", "yes"]
        case .markup:
            return []
        case .css:
            return [
                "absolute", "auto", "block", "bold", "border-box", "bottom", "center",
                "column", "dashed", "dotted", "fixed", "flex", "grid", "hidden", "inherit",
                "initial", "inline", "inline-block", "italic", "left", "none", "normal",
                "nowrap", "pointer", "relative", "right", "row", "solid", "sticky",
                "stretch", "top", "transparent", "unset", "visible", "wrap",
            ]
        case .sql:
            return [
                "add", "all", "alter", "and", "as", "asc", "between", "by", "case", "check",
                "column", "constraint", "create", "database", "default", "delete", "desc",
                "distinct", "drop", "else", "end", "exists", "foreign", "from", "full",
                "grant", "group", "having", "in", "index", "inner", "insert", "into", "is",
                "join", "key", "left", "like", "limit", "not", "null", "offset", "on", "or",
                "order", "outer", "primary", "references", "replace", "returning", "right",
                "select", "set", "table", "then", "unique", "update", "using", "values",
                "view", "when", "where", "with",
            ]
        case .php:
            return [
                "abstract", "and", "array", "as", "break", "callable", "case", "catch", "class",
                "clone", "const", "continue", "declare", "default", "do", "echo", "else",
                "elseif", "empty", "enddeclare", "endfor", "endforeach", "endif", "endswitch",
                "endwhile", "eval", "exit", "extends", "false", "final", "finally", "fn", "for",
                "foreach", "function", "global", "goto", "if", "implements", "include",
                "include_once", "instanceof", "insteadof", "interface", "isset", "list",
                "match", "namespace", "new", "null", "or", "print", "private", "protected",
                "public", "readonly", "require", "require_once", "return", "static", "switch",
                "throw", "trait", "true", "try", "unset", "use", "var", "while", "xor", "yield",
            ]
        case .dart:
            return [
                "abstract", "as", "assert", "async", "await", "base", "break", "case", "catch",
                "class", "const", "continue", "covariant", "default", "do", "dynamic", "else",
                "enum", "export", "extends", "extension", "factory", "false", "final", "finally",
                "for", "get", "if", "implements", "import", "in", "interface", "is", "late",
                "library", "mixin", "new", "null", "on", "operator", "part", "required",
                "return", "sealed", "set", "show", "static", "super", "switch", "this", "throw",
                "true", "try", "typedef", "var", "void", "when", "while", "with", "yield",
            ]
        case .scala:
            return [
                "abstract", "case", "catch", "class", "def", "derives", "do", "else", "end",
                "enum", "export", "extends", "extension", "false", "final", "finally", "for",
                "given", "if", "implicit", "import", "infix", "inline", "lazy", "match", "new",
                "null", "object", "opaque", "open", "override", "package", "private",
                "protected", "return", "sealed", "super", "then", "this", "throw", "trait",
                "transparent", "true", "try", "type", "using", "val", "var", "while", "with",
                "yield",
            ]
        case .lua:
            return [
                "and", "break", "do", "else", "elseif", "end", "false", "for", "function",
                "goto", "if", "in", "local", "nil", "not", "or", "repeat", "return", "then",
                "true", "until", "while",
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
        case .python, .shell, .ruby, .yaml: return ["#"]
        case .sql, .lua: return ["--"]
        case .php: return ["//", "#"]
        case .markup: return ["<!--"]
        case .css: return ["/*"]
        case .json: return []
        case .plain: return []
        default: return ["//"]
        }
    }
}

enum SyntaxHighlighter {
    // IDEA / JetBrains 风格配色：关键词、字符串、数字、类型、方法、注解与注释
    // 分别着色，并保留适合深浅色背景的对比度。
    static let keywordColor = adaptive(0x0033B3, 0xCC7832)
    static let numberColor = adaptive(0x1750EB, 0x6897BB)
    static let stringColor = adaptive(0x067D17, 0x6A8759)
    static let typeColor = adaptive(0x00627A, 0x4EC9B0)
    static let functionColor = adaptive(0x7A3E9D, 0xDCDCAA)
    static let propertyColor = adaptive(0x660E7A, 0x9876AA)
    static let annotationColor = adaptive(0x9E7B00, 0xBBB529)
    static let commentColor = adaptive(0x8C8C8C, 0x7A7E85)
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
    private static let annotationRegex = try? NSRegularExpression(
        pattern: #"@[A-Za-z_][A-Za-z0-9_]*"#
    )
    private static let functionRegex = try? NSRegularExpression(
        pattern: #"\b[A-Za-z_][A-Za-z0-9_]*(?=\s*\()"#
    )
    private static let propertyRegex = try? NSRegularExpression(
        pattern: #"\b[A-Za-z_][A-Za-z0-9_.-]*(?=\s*[:=])"#
    )
    private static let markupTagRegex = try? NSRegularExpression(
        pattern: #"</?[A-Za-z][A-Za-z0-9:_-]*|/?>"#
    )
    private static let hexColorRegex = try? NSRegularExpression(
        pattern: #"#[0-9A-Fa-f]{3,8}\b"#
    )
    private static let stringRegex = try? NSRegularExpression(
        pattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#
    )

    /// Compiled once per language instead of once per rendered line.
    private static let keywordRegexes: [SyntaxLanguage: NSRegularExpression] = {
        var compiled: [SyntaxLanguage: NSRegularExpression] = [:]
        for language in [
            SyntaxLanguage.swift, .java, .kotlin, .javascript, .typescript,
            .python, .ruby, .go, .rust, .cFamily, .csharp, .json, .yaml,
            .markup, .css, .sql, .php, .dart, .scala, .lua, .shell,
        ] {
            let keywords = language.keywords
            guard !keywords.isEmpty else { continue }
            let escaped = keywords
                .sorted()
                .map(NSRegularExpression.escapedPattern(for:))
                .joined(separator: "|")
            let options: NSRegularExpression.Options = language.caseInsensitiveKeywords
                ? [.caseInsensitive]
                : []
            if let regex = try? NSRegularExpression(
                pattern: "\\b(?:\(escaped))\\b",
                options: options
            ) {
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

        // Annotations / attributes (e.g. @MainActor, @Override).
        for match in annotationRegex?.matches(in: text, range: fullRange) ?? [] {
            guard !reserved.intersects(
                integersIn: match.range.location..<(match.range.location + match.range.length)
            ) else { continue }
            result.addAttribute(.foregroundColor, value: annotationColor, range: match.range)
            reserved.insert(integersIn: match.range.location..<(match.range.location + match.range.length))
        }

        // Capitalised type names (only outside comments/strings/keywords).
        for match in typeRegex?.matches(in: text, range: fullRange) ?? [] {
            guard !reserved.intersects(
                integersIn: match.range.location..<(match.range.location + match.range.length)
            ) else { continue }
            let word = ns.substring(with: match.range)
            guard !language.isKeyword(word) else { continue }
            result.addAttribute(.foregroundColor, value: typeColor, range: match.range)
            reserved.insert(integersIn: match.range.location..<(match.range.location + match.range.length))
        }

        // Function/method names immediately before an opening parenthesis.
        for match in functionRegex?.matches(in: text, range: fullRange) ?? [] {
            guard !reserved.intersects(
                integersIn: match.range.location..<(match.range.location + match.range.length)
            ) else { continue }
            let word = ns.substring(with: match.range)
            guard !language.isKeyword(word) else { continue }
            result.addAttribute(.foregroundColor, value: functionColor, range: match.range)
            reserved.insert(integersIn: match.range.location..<(match.range.location + match.range.length))
        }

        // Markup tag names and angle brackets.
        if language == .markup {
            for match in markupTagRegex?.matches(in: text, range: fullRange) ?? [] {
                guard !reserved.intersects(
                    integersIn: match.range.location..<(match.range.location + match.range.length)
                ) else { continue }
                result.addAttribute(.foregroundColor, value: keywordColor, range: match.range)
                reserved.insert(integersIn: match.range.location..<(match.range.location + match.range.length))
            }
        }

        // Keys / property names before `:` or `=` (JSON, YAML, CSS, markup).
        if [.json, .yaml, .css, .markup].contains(language) {
            for match in propertyRegex?.matches(in: text, range: fullRange) ?? [] {
                guard !reserved.intersects(
                    integersIn: match.range.location..<(match.range.location + match.range.length)
                ) else { continue }
                result.addAttribute(.foregroundColor, value: propertyColor, range: match.range)
                reserved.insert(integersIn: match.range.location..<(match.range.location + match.range.length))
            }
        }

        // CSS hex colors (#fff / #aabbcc).
        if language == .css {
            for match in hexColorRegex?.matches(in: text, range: fullRange) ?? [] {
                guard !reserved.intersects(
                    integersIn: match.range.location..<(match.range.location + match.range.length)
                ) else { continue }
                result.addAttribute(.foregroundColor, value: numberColor, range: match.range)
                reserved.insert(integersIn: match.range.location..<(match.range.location + match.range.length))
            }
        }

        let immutable = NSAttributedString(attributedString: result)
        cache.setObject(immutable, forKey: cacheKey, cost: text.utf8.count)
        return AttributedString(immutable)
    }

    /// Highlights a multi-line code block line by line so comments and strings
    /// do not leak across lines; used by fenced code blocks in Markdown preview.
    static func highlightedCode(
        _ text: String,
        language: SyntaxLanguage,
        enabled: Bool = true,
        appearance: String = ""
    ) -> AttributedString {
        guard enabled, language != .plain, text.contains("\n") else {
            return highlighted(text, language: language, enabled: enabled, appearance: appearance)
        }
        let lines = text.components(separatedBy: "\n")
        var output = AttributedString()
        for (index, line) in lines.enumerated() {
            if index > 0 {
                output += AttributedString("\n")
            }
            if !line.isEmpty {
                output += highlighted(
                    line,
                    language: language,
                    enabled: enabled,
                    appearance: appearance
                )
            }
        }
        return output
    }

    /// 生成供 NSTextView/NSTextStorage 展示的整段多行高亮文本。
    static func attributedString(
        _ text: String,
        language: SyntaxLanguage,
        font: NSFont
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let lines = text.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: "\n", attributes: [.foregroundColor: baseColor]))
            }
            guard !line.isEmpty else { continue }
            let highlightedLine = highlighted(line, language: language)
            result.append(NSAttributedString(highlightedLine))
        }
        result.addAttribute(.font, value: font, range: NSRange(location: 0, length: result.length))
        return result
    }

    private static func styledPlain(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.foregroundColor: baseColor])
    }
}
