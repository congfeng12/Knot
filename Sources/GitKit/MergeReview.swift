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
    /// Organizes every file's hunks by relevance, then places files that add
    /// new declarations before files with only edits. Files without hunks are
    /// returned untouched (their metadata is preserved).
    public static func organize(_ files: [FileDiff]) -> [FileDiff] {
        var reorganized: [FileDiff] = []
        reorganized.reserveCapacity(files.count)
        for file in files {
            if Task.isCancelled { return files }
            let hunks = organizeHunks(file.hunks)
            guard hunks != file.hunks else {
                reorganized.append(file)
                continue
            }
            reorganized.append(FileDiff(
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
            ))
        }
        // Precompute ranks and declaration flags once per file. Calling
        // `containsAddedDeclaration` inside the sort comparator rescanned all
        // hunk lines O(F log F) times for large diffs.
        let decorated = reorganized.map { file -> (file: FileDiff, category: Int, hasDeclaration: Bool) in
            (
                file,
                fileCategoryRank(file),
                containsAddedDeclaration(file)
            )
        }
        return decorated.sorted { lhs, rhs in
            if lhs.category != rhs.category { return lhs.category < rhs.category }
            if lhs.hasDeclaration != rhs.hasDeclaration { return lhs.hasDeclaration }
            return fileOrderedBefore(lhs.file, rhs.file)
        }.map(\.file)
    }

    /// Default file order used when relevance organization is off: group by
    /// change type (added, modified, renamed, deleted), then sort by display
    /// path. Deterministic so toggling the organize switch always settles on
    /// the same file order.
    public static func sortByNameAndType(_ files: [FileDiff]) -> [FileDiff] {
        if Task.isCancelled { return files }
        let decorated = files.map { file -> (file: FileDiff, category: Int, changeRank: Int, path: String) in
            (file, fileCategoryRank(file), changeTypeRank(file), file.displayPath)
        }
        return decorated.sorted { lhs, rhs in
            if lhs.category != rhs.category { return lhs.category < rhs.category }
            if lhs.changeRank != rhs.changeRank { return lhs.changeRank < rhs.changeRank }
            let comparison = lhs.path.localizedStandardCompare(rhs.path)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            return lhs.file.id < rhs.file.id
        }.map(\.file)
    }

    /// Whether any hunk in the file adds a new method/type declaration.
    public static func containsAddedDeclaration(_ file: FileDiff) -> Bool {
        file.hunks.contains(where: isDeclarationHunk)
    }

    private static func fileOrderedBefore(_ lhs: FileDiff, _ rhs: FileDiff) -> Bool {
        let lhsCategory = fileCategoryRank(lhs)
        let rhsCategory = fileCategoryRank(rhs)
        if lhsCategory != rhsCategory { return lhsCategory < rhsCategory }
        let lhsRank = changeTypeRank(lhs)
        let rhsRank = changeTypeRank(rhs)
        if lhsRank != rhsRank { return lhsRank < rhsRank }
        let comparison = lhs.displayPath.localizedStandardCompare(rhs.displayPath)
        if comparison != .orderedSame { return comparison == .orderedAscending }
        return lhs.id < rhs.id
    }

    /// Code files always sort above text/document files, independent of the
    /// relevance toggle. Non-code text (Markdown, JSON, properties, logs, …)
    /// and binary files share the trailing group.
    private static let codeExtensions: Set<String> = [
        "swift", "m", "mm", "h", "c", "cc", "cpp", "cxx", "hpp", "hh",
        "java", "kt", "kts", "groovy", "scala", "js", "mjs", "cjs", "jsx",
        "ts", "tsx", "py", "pyi", "rb", "go", "rs", "cs", "dart", "lua",
        "php", "sh", "bash", "zsh", "fish", "sql", "vue", "svelte", "html",
        "htm", "css", "scss", "sass", "less", "gradle",
    ]

    private static let codeFileNames: Set<String> = [
        "makefile", "dockerfile", "podfile", "gemfile", "rakefile", "gradlew",
    ]

    private static func fileCategoryRank(_ file: FileDiff) -> Int {
        guard file.kind == .text else { return 1 }
        let path = file.newPath.isEmpty ? file.oldPath : file.newPath
        let extensionName = (path as NSString).pathExtension.lowercased()
        if !extensionName.isEmpty, codeExtensions.contains(extensionName) {
            return 0
        }
        let fileName = (path as NSString).lastPathComponent.lowercased()
        return codeFileNames.contains(fileName) ? 0 : 1
    }

    /// Added files first, then modified, renamed and deleted files. Binary
    /// and text files share the same status rank so status grouping stays
    /// predictable across repositories.
    private static func changeTypeRank(_ file: FileDiff) -> Int {
        if file.isNewFile { return 0 }
        if file.isDeletedFile { return 3 }
        if file.oldPath != file.newPath { return 2 }
        return 1
    }

    /// Names declared by added lines in a hunk (functions, methods, types).
    public static func addedDeclarationNames(in hunk: DiffHunk) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        for line in hunk.lines where line.kind == .addition {
            if Task.isCancelled { return names }
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("//"),
                  !trimmed.hasPrefix("*"),
                  !trimmed.hasPrefix("/*") else { continue }
            let sanitized = strippingStringsAndComments(trimmed)
            guard !sanitized.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            for name in declarationNames(inLine: sanitized) where seen.insert(name).inserted {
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
        if Task.isCancelled { return hunks }
        let declarations = hunks.map { addedDeclarationNames(in: $0) }
        if Task.isCancelled { return hunks }
        let declaredNames = Set(declarations.flatMap { $0 })
        guard !declaredNames.isEmpty else { return hunks }

        // Index where each declared name is mentioned once, instead of
        // compiling a regex and rescanning every hunk for every declaration.
        let nameToHunks = mentionsByDeclaredName(declaredNames, in: hunks)
        let sections = hunks.map { normalizedSection($0.section) }

        var output: [DiffHunk] = []
        var emitted = Set<Int>()

        for index in hunks.indices where !declarations[index].isEmpty {
            if Task.isCancelled { return hunks }
            guard !emitted.contains(index) else { continue }
            emitted.insert(index)
            output.append(hunks[index])

            let related = relatedHunkIndices(
                for: index,
                names: declarations[index],
                declarations: declarations,
                emitted: emitted,
                sections: sections,
                nameToHunks: nameToHunks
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
        declarations: [[String]],
        emitted: Set<Int>,
        sections: [String],
        nameToHunks: [String: [Int]]
    ) -> [Int] {
        let primarySection = sections[primaryIndex]
        let lowercaseNames = names.map { $0.lowercased() }
        var candidates = Set<Int>()

        if !primarySection.isEmpty {
            for index in sections.indices where sections[index] == primarySection {
                candidates.insert(index)
            }
        }
        for name in names {
            if let matched = nameToHunks[name] {
                candidates.formUnion(matched)
            }
        }
        // Preserve the previous "section mentions the method name" match for
        // section strings that contain more than the method name.
        if !lowercaseNames.isEmpty {
            for index in sections.indices where !sections[index].isEmpty {
                if lowercaseNames.contains(where: { sections[index].contains($0) }) {
                    candidates.insert(index)
                }
            }
        }

        candidates.remove(primaryIndex)
        return candidates.filter { index in
            !emitted.contains(index) && declarations[index].isEmpty
        }.sorted()
    }

    /// Maps each declared name to the hunks whose lines contain that exact
    /// identifier token.
    private static func mentionsByDeclaredName(
        _ names: Set<String>,
        in hunks: [DiffHunk]
    ) -> [String: [Int]] {
        guard !names.isEmpty else { return [:] }
        var result: [String: [Int]] = [:]
        for (hunkIndex, hunk) in hunks.enumerated() {
            if Task.isCancelled { return result }
            var matchedInHunk = Set<String>()
            for line in hunk.lines {
                let trimmed = line.text.trimmingCharacters(in: .whitespaces)
                // Comment-only lines are poor evidence of a real usage site.
                guard !trimmed.hasPrefix("//"), !trimmed.hasPrefix("*"), !trimmed.hasPrefix("/*") else {
                    continue
                }
                for token in line.text.split(whereSeparator: { character in
                    !(character.isLetter || character.isNumber || character == "_" || character == "$")
                }) {
                    let name = String(token)
                    guard names.contains(name), matchedInHunk.insert(name).inserted else {
                        continue
                    }
                    result[name, default: []].append(hunkIndex)
                }
            }
        }
        return result
    }

    private static func normalizedSection(_ section: String) -> String {
        section.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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

    /// Removes string literal contents and trailing `//` comments before
    /// declaration matching, so text such as `"func foo("` inside a string or
    /// comment is not mistaken for a new declaration.
    private static func strippingStringsAndComments(_ line: String) -> String {
        guard line.contains("\"") || line.contains("'") || line.contains("`") || line.contains("//") else {
            return line
        }
        var result = ""
        var quote: Character?
        var escaped = false
        let characters = Array(line)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if let activeQuote = quote {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == activeQuote {
                    quote = nil
                    result.append(character)
                }
            } else if character == "/", index + 1 < characters.count, characters[index + 1] == "/" {
                break
            } else if character == "\"" || character == "'" || character == "`" {
                quote = character
                result.append(character)
            } else {
                result.append(character)
            }
            index += 1
        }
        return result
    }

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
