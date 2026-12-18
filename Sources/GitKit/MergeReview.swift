import Foundation

/// Result of comparing a source branch against its merge base with a target
/// branch, used by the merge code-review preview.
public struct MergeReviewDiff: Sendable, Hashable {
    public let mergeBase: String?
    public let sourceOID: String
    public let targetOID: String
    public let files: [FileDiff]
    public let commitCount: Int
    public let hasMergeBase: Bool

    public init(
        mergeBase: String?,
        sourceOID: String,
        targetOID: String,
        files: [FileDiff],
        commitCount: Int = 0,
        hasMergeBase: Bool = true
    ) {
        self.mergeBase = mergeBase
        self.sourceOID = sourceOID
        self.targetOID = targetOID
        self.files = files
        self.commitCount = commitCount
        self.hasMergeBase = hasMergeBase
    }

    public var additions: Int { files.reduce(0) { $0 + $1.additions } }
    public var removals: Int { files.reduce(0) { $0 + $1.removals } }
}

/// Reorders diff hunks for code review: hunks that introduce a new method or
/// type are placed first, immediately followed by the hunks that modify or
/// reference that declaration. Remaining hunks keep Git's original order.
///
/// The organizer is deterministic and language-aware only through lightweight
/// syntax patterns, so it works for Swift, Java/Kotlin, JavaScript/TypeScript,
/// Go, Python, Ruby, Rust and C# without a parser dependency.
public enum MergeReviewOrganizer {
    /// Returns the same files in their original order with each file's hunks
    /// reorganized. Files without hunks are returned untouched.
    public static func organize(_ files: [FileDiff]) -> [FileDiff] {
        files.map { file in
            let hunks = organizeHunks(file.hunks)
            guard hunks != file.hunks else { return file }
            return FileDiff(
                oldPath: file.oldPath,
                newPath: file.newPath,
                kind: file.kind,
                hunks: hunks,
                isNewFile: file.isNewFile,
                isDeletedFile: file.isDeletedFile,
                oldMode: file.oldMode,
                newMode: file.newMode,
                notice: file.notice,
                isTruncated: file.isTruncated
            )
        }
    }

    /// Names declared by added lines in a hunk (functions, methods, types).
    public static func addedDeclarationNames(in hunk: DiffHunk) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        for line in hunk.lines where line.kind == .addition {
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("//"),
                  !trimmed.hasPrefix("*"),
                  !trimmed.hasPrefix("/*") else { continue }
            for name in declarationNames(inLine: trimmed) where seen.insert(name).inserted {
                names.append(name)
            }
        }
        return names
    }

    /// Exposed for focused tests: whether a hunk contains a new declaration.
    public static func isDeclarationHunk(_ hunk: DiffHunk) -> Bool {
        !addedDeclarationNames(in: hunk).isEmpty
    }

    // MARK: - Ordering

    private static func organizeHunks(_ hunks: [DiffHunk]) -> [DiffHunk] {
        guard hunks.count > 1 else { return hunks }
        let declarations = hunks.map { addedDeclarationNames(in: $0) }
        guard declarations.contains(where: { !$0.isEmpty }) else { return hunks }

        var output: [DiffHunk] = []
        var emitted = Set<Int>()

        for index in hunks.indices where !declarations[index].isEmpty {
            guard !emitted.contains(index) else { continue }
            emitted.insert(index)
            output.append(hunks[index])

            let related = relatedHunkIndices(
                for: index,
                names: declarations[index],
                hunks: hunks,
                declarations: declarations,
                emitted: emitted
            )
            for relatedIndex in related {
                emitted.insert(relatedIndex)
                output.append(hunks[relatedIndex])
            }
        }

        for index in hunks.indices where !emitted.contains(index) {
            output.append(hunks[index])
        }
        return output
    }

    private static func relatedHunkIndices(
        for primaryIndex: Int,
        names: [String],
        hunks: [DiffHunk],
        declarations: [[String]],
        emitted: Set<Int>
    ) -> [Int] {
        let primarySection = normalizedSection(hunks[primaryIndex].section)
        var candidates: [Int] = []
        for index in hunks.indices where index != primaryIndex && !emitted.contains(index) {
            // Other new declarations keep their own review group.
            guard declarations[index].isEmpty else { continue }
            let hunk = hunks[index]
            let section = normalizedSection(hunk.section)
            if !primarySection.isEmpty, section == primarySection {
                candidates.append(index)
                continue
            }
            if names.contains(where: { name in
                mentions(name: name, in: hunk) || section.contains(name.lowercased())
            }) {
                candidates.append(index)
            }
        }
        return candidates
    }

    private static func normalizedSection(_ section: String) -> String {
        section.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func mentions(name: String, in hunk: DiffHunk) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        guard let regex = try? NSRegularExpression(pattern: "\\b\(escaped)\\b") else {
            return false
        }
        for line in hunk.lines {
            let text = line.text
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if regex.firstMatch(in: text, range: range) != nil { return true }
        }
        return false
    }

    // MARK: - Declaration detection

    private static let declarationPatterns: [NSRegularExpression] = {
        let rawPatterns = [
            // Swift / Go: func name( or func name<
            #"(?:^|\s)func\s+([A-Za-z_][A-Za-z0-9_]*)\s*[<(]"#,
            // Go method receiver: func (r *T) name(
            #"(?:^|\s)func\s+\([^)]*\)\s*([A-Za-z_][A-Za-z0-9_]*)\s*\("#,
            // Kotlin: fun name(
            #"(?:^|\s)fun\s+([A-Za-z_][A-Za-z0-9_]*)\s*[<(]"#,
            // Python / Ruby: def name( or def name:
            #"(?:^|\s)def\s+([A-Za-z_][A-Za-z0-9_]*)\s*[:( ]"#,
            // Rust: fn name(
            #"(?:^|\s)fn\s+([A-Za-z_][A-Za-z0-9_]*)\s*[<(]"#,
            // JS/TS: function name(
            #"(?:^|\s)function\s+\*?\s*([A-Za-z_$][A-Za-z0-9_$]*)\s*\("#,
            // JS/TS arrow: const name = (args) =>
            #"(?:^|\s)(?:const|let|var)\s+([A-Za-z_$][A-Za-z0-9_$]*)\s*=\s*(?:async\s*)?(?:\([^)]*\)|[A-Za-z_$][A-Za-z0-9_$]*)\s*=>"#,
            // Type declarations across common languages
            #"(?:^|\s)(?:class|struct|interface|enum|protocol|record|object|trait)\s+([A-Za-z_$][A-Za-z0-9_$]*)"#,
            // Java/C#/C++ and similar: modifiers/return type followed by name(...) {
            #"^\s*(?:(?:public|private|protected|internal|static|final|abstract|synchronized|native|default|override|async|open|sealed|virtual|extern|inline|const)\s+)*(?:[A-Za-z_][\w<>\[\],.?]*(?:\s*<[^>]*>)?\s+)+([A-Za-z_$][A-Za-z0-9_$]*)\s*\([^;]*\)\s*(?:throws\s+[\w.,\s]+)?\{\s*$"#,
        ]
        return rawPatterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    private static let nonDeclarationKeywords: Set<String> = [
        "if", "else", "for", "while", "switch", "case", "catch", "return",
        "new", "throw", "throws", "do", "try", "guard", "defer", "repeat",
        "sizeof", "typeof", "nameof", "await", "yield", "using", "lock",
    ]

    private static func declarationNames(inLine line: String) -> [String] {
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        var names: [String] = []
        for regex in declarationPatterns {
            guard let match = regex.firstMatch(in: line, range: nsRange),
                  match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: line) else { continue }
            let name = String(line[range])
            guard !name.isEmpty,
                  !nonDeclarationKeywords.contains(name.lowercased()) else { continue }
            // The generic Java/C# pattern requires a brace; JVM control-flow
            // lines such as `if (x) {` are filtered by the keyword list.
            if !names.contains(name) { names.append(name) }
        }
        return names
    }
}
