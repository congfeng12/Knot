import Foundation

/// A single matched source line produced by the in-memory snapshot index.
struct MergeSourceMatch: Hashable, Sendable {
    let path: String
    let line: Int
    /// Query names that appear as whole identifiers on this line.
    let matchedNames: [String]
}

/// Reads several `<revision>:<path>` blobs through one `git cat-file --batch`
/// process. This replaces spawning a separate `git show` process per file,
/// which dominated reference analysis on medium and large repositories.
enum GitBlobBatchLoader {
    struct Entry: Sendable {
        let path: String
        let bytes: [UInt8]?
        let truncated: Bool
    }

    /// One object to read through `cat-file --batch`. `object` may be either a
    /// revision:path spec or an already-resolved object id; passing object ids
    /// from `ls-tree` avoids a tree walk for every path in large snapshots.
    struct Request: Sendable {
        let path: String
        let object: String
    }

    static func load(
        repository: GitRepository,
        paths: [String],
        revision: String,
        maxFileBytes: Int,
        maxOutputBytes: Int,
        timeout: TimeInterval = 30
    ) async throws -> [Entry] {
        let requests = paths.compactMap { path -> Request? in
            guard !path.isEmpty,
                  !path.contains("\n"),
                  !path.contains("\u{0}") else { return nil }
            return Request(path: path, object: "\(revision):\(path)")
        }
        let entries = try await load(
            repository: repository,
            requests: requests,
            maxFileBytes: maxFileBytes,
            maxOutputBytes: maxOutputBytes,
            timeout: timeout
        )
        if entries.count == paths.count, requests.count == paths.count {
            return entries
        }
        var byPath: [String: Entry] = [:]
        for entry in entries { byPath[entry.path] = entry }
        return paths.map { byPath[$0] ?? Entry(path: $0, bytes: nil, truncated: false) }
    }

    static func load(
        repository: GitRepository,
        requests: [Request],
        maxFileBytes: Int,
        maxOutputBytes: Int,
        timeout: TimeInterval = 30
    ) async throws -> [Entry] {
        let paths = requests.map(\.path)
        var validRequests: [Request] = []
        validRequests.reserveCapacity(requests.count)
        var input = Data()
        for request in requests {
            guard !request.path.isEmpty,
                  !request.path.contains("\n"),
                  !request.path.contains("\u{0}"),
                  !request.object.isEmpty,
                  !request.object.contains("\n") else { continue }
            validRequests.append(request)
            input.append(Data("\(request.object)\n".utf8))
        }
        guard !validRequests.isEmpty else {
            return paths.map { Entry(path: $0, bytes: nil, truncated: false) }
        }
        try Task.checkCancellation()
        let arguments = ["-c", "core.quotePath=false", "cat-file", "--batch"]
        let result = try await repository.run(
            arguments,
            options: GitRunOptions(
                standardInput: input,
                timeout: timeout,
                maxOutputBytes: maxOutputBytes,
                outputLimitPolicy: .truncate
            )
        )
        if result.truncated {
            let validPaths = Set(validRequests.map(\.path))
            return paths.map {
                Entry(path: $0, bytes: nil, truncated: validPaths.contains($0))
            }
        }
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: result.stderrString
            )
        }
        let data = result.stdout
        var cursor = data.startIndex
        var byPath: [String: Entry] = [:]
        byPath.reserveCapacity(validRequests.count)
        for request in validRequests {
            let path = request.path
            guard cursor < data.endIndex,
                  let newline = data[cursor...].firstIndex(of: 0x0A) else {
                break
            }
            let header = String(decoding: data[cursor..<newline], as: UTF8.self)
            cursor = data.index(after: newline)
            if header.hasSuffix(" missing") {
                byPath[path] = Entry(path: path, bytes: nil, truncated: false)
                continue
            }
            let parts = header.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 3, let size = Int(parts[2]), size >= 0 else { break }
            let remaining = data.distance(from: cursor, to: data.endIndex)
            guard size <= remaining else { break }
            let contentEnd = data.index(cursor, offsetBy: size)
            let content = data[cursor..<contentEnd]
            cursor = contentEnd
            if cursor < data.endIndex {
                cursor = data.index(after: cursor)
            }
            if size > maxFileBytes {
                byPath[path] = Entry(path: path, bytes: nil, truncated: true)
                continue
            }
            if content.prefix(8 * 1024).contains(0) {
                byPath[path] = Entry(path: path, bytes: nil, truncated: false)
                continue
            }
            let bytes = Array(content)
            guard String(bytes: bytes, encoding: .utf8) != nil else {
                byPath[path] = Entry(path: path, bytes: nil, truncated: false)
                continue
            }
            byPath[path] = Entry(path: path, bytes: bytes, truncated: false)
        }
        return paths.map { byPath[$0] ?? Entry(path: $0, bytes: nil, truncated: false) }
    }
}

/// In-memory inverted index of all analyzable source files in one snapshot.
///
/// Building the index reads the source snapshot once (`ls-tree` +
/// `cat-file --batch`) and records, for each identifier, the files that contain
/// it. Reference traversal then becomes dictionary lookups instead of running
/// a full-tree `git grep` on every BFS depth level; only files that actually
/// contain an active symbol name are tokenized for exact line locations.
struct MergeSourceIndex: Sendable {
    private struct File: Sendable {
        let path: String
        let bytes: [UInt8]
    }

    let revision: String
    let isTruncated: Bool
    private let files: [File]
    private let fileIndexByPath: [String: Int]
    private let fileIndicesByName: [String: [Int]]

    static func load(
        repository: GitRepository,
        revision: String,
        maxFileBytes: Int,
        maxOutputBytes: Int
    ) async throws -> MergeSourceIndex {
        try Task.checkCancellation()
        let listArguments = [
            "-c", "core.quotePath=false",
            "ls-tree", "-r", "-z", revision,
        ]
        let listResult = try await repository.run(
            listArguments,
            options: GitRunOptions(
                timeout: 30,
                maxOutputBytes: 64 * 1024 * 1024,
                outputLimitPolicy: .truncate
            )
        )
        guard listResult.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: listArguments,
                exitCode: listResult.exitCode,
                message: listResult.stderrString
            )
        }
        var requests: [GitBlobBatchLoader.Request] = []
        for rawEntry in listResult.stdout.split(separator: 0, omittingEmptySubsequences: true) {
            guard let tabIndex = rawEntry.firstIndex(of: 0x09) else { continue }
            let meta = rawEntry[rawEntry.startIndex..<tabIndex]
            let metaParts = meta.split(separator: 0x20, omittingEmptySubsequences: true)
            guard metaParts.count >= 3, metaParts[1] == Data("blob".utf8) else { continue }
            let path = String(decoding: rawEntry[rawEntry.index(after: tabIndex)...], as: UTF8.self)
            guard !path.isEmpty,
                  !path.contains("\n"),
                  SourceReferenceParser.isAnalyzableFile(path: path) else { continue }
            let objectID = String(decoding: metaParts[2], as: UTF8.self)
            guard !objectID.isEmpty else { continue }
            requests.append(GitBlobBatchLoader.Request(path: path, object: objectID))
        }
        guard !requests.isEmpty else {
            return MergeSourceIndex(
                revision: revision,
                isTruncated: listResult.truncated,
                files: [],
                fileIndexByPath: [:],
                fileIndicesByName: [:]
            )
        }
        try Task.checkCancellation()
        let entries = try await GitBlobBatchLoader.load(
            repository: repository,
            requests: requests,
            maxFileBytes: maxFileBytes,
            maxOutputBytes: maxOutputBytes,
            timeout: 60
        )
        var files: [File] = []
        files.reserveCapacity(entries.count)
        var fileIndexByPath: [String: Int] = [:]
        fileIndexByPath.reserveCapacity(entries.count)
        var fileIndicesByName: [String: [Int]] = [:]
        fileIndicesByName.reserveCapacity(65_536)
        var truncated = listResult.truncated
        for entry in entries {
            if entry.truncated { truncated = true }
            guard let bytes = entry.bytes else { continue }
            let fileIndex = files.count
            files.append(File(path: entry.path, bytes: bytes))
            fileIndexByPath[entry.path] = fileIndex
            Self.indexIdentifiers(
                in: bytes,
                path: entry.path,
                fileIndex: fileIndex,
                into: &fileIndicesByName
            )
        }
        return MergeSourceIndex(
            revision: revision,
            isTruncated: truncated,
            files: files,
            fileIndexByPath: fileIndexByPath,
            fileIndicesByName: fileIndicesByName
        )
    }

    private static let importKeyword = Array("import".utf8)
    private static let packageKeyword = Array("package".utf8)
    private static let includeKeyword = Array("#include".utf8)
    private static let importHashKeyword = Array("#import".utf8)
    private static let fromKeyword = Array("from".utf8)
    private static let usingKeyword = Array("using".utf8)

    private static func matchesASCII(
        _ bytes: [UInt8],
        at start: Int,
        end: Int,
        literal: [UInt8]
    ) -> Bool {
        guard start + literal.count <= end else { return false }
        for offset in 0..<literal.count where bytes[start + offset] != literal[offset] {
            return false
        }
        return true
    }

    /// Lines that cannot contain a source-level reference: blank lines,
    /// comment-only lines and import/package directives. The analyzer discards
    /// these after parsing anyway (comments are blanked by the sanitizer and
    /// imports are filtered explicitly), so skipping them while indexing both
    /// speeds up indexing and avoids pulling unrelated candidate files into
    /// the BFS because of import lists.
    private static func shouldSkipLine(
        _ bytes: [UInt8],
        start lineStart: Int,
        end lineEnd: Int,
        hashComments: Bool,
        pythonFromImport: Bool
    ) -> Bool {
        var start = lineStart
        while start < lineEnd {
            let byte = bytes[start]
            if byte == 32 || byte == 9 || byte == 13 {
                start += 1
            } else {
                break
            }
        }
        guard start < lineEnd else { return true }
        let first = bytes[start]
        if first == 47 { // '/'
            if start + 1 < lineEnd {
                let next = bytes[start + 1]
                if next == 47 || next == 42 { return true }
            }
        }
        if first == 42 { // '*' block comment continuation line
            if start + 1 >= lineEnd || bytes[start + 1] == 32 || bytes[start + 1] == 9 {
                return true
            }
        }
        if hashComments, first == 35 { // '#'
            return true
        }
        if first == 35 { // '#include' / '#import'
            if matchesASCII(bytes, at: start, end: lineEnd, literal: includeKeyword)
                || matchesASCII(bytes, at: start, end: lineEnd, literal: importHashKeyword) {
                return true
            }
        }
        guard first >= 97, first <= 122 else { return false }
        if matchesASCII(bytes, at: start, end: lineEnd, literal: importKeyword) {
            let after = start + importKeyword.count
            if after >= lineEnd {
                return true
            }
            let next = bytes[after]
            if next == 32 || next == 9 || next == 40 || next == 123 { return true }
        }
        if matchesASCII(bytes, at: start, end: lineEnd, literal: packageKeyword) {
            let after = start + packageKeyword.count
            if after >= lineEnd {
                return true
            }
            let next = bytes[after]
            if next == 32 || next == 9 || next == 59 || next == 123 { return true }
        }
        if pythonFromImport, matchesASCII(bytes, at: start, end: lineEnd, literal: fromKeyword) {
            let after = start + fromKeyword.count
            if after < lineEnd, bytes[after] == 32 || bytes[after] == 9 {
                return true
            }
        }
        if matchesASCII(bytes, at: start, end: lineEnd, literal: usingKeyword) {
            let after = start + usingKeyword.count
            if after < lineEnd, bytes[after] == 32 || bytes[after] == 9 {
                // C# `using Namespace;` directives; keep `using (...)` statements.
                var hasParen = false
                var index = after
                while index < lineEnd {
                    if bytes[index] == 40 { hasParen = true; break }
                    index += 1
                }
                if !hasParen { return true }
            }
        }
        return false
    }

    private static func indexIdentifiers(
        in bytes: [UInt8],
        path: String,
        fileIndex: Int,
        into index: inout [String: [Int]]
    ) {
        let lowerPath = path.lowercased()
        let hashComments = lowerPath.hasSuffix(".py") || lowerPath.hasSuffix(".pyi")
            || lowerPath.hasSuffix(".rb")
        let pythonFromImport = lowerPath.hasSuffix(".py") || lowerPath.hasSuffix(".pyi")
        let count = bytes.count
        var lineStart = 0
        var cursor = 0
        while cursor <= count {
            if cursor == count || bytes[cursor] == 0x0A {
                if !shouldSkipLine(
                    bytes,
                    start: lineStart,
                    end: cursor,
                    hashComments: hashComments,
                    pythonFromImport: pythonFromImport
                ) {
                    indexTokens(
                        in: bytes,
                        start: lineStart,
                        end: cursor,
                        fileIndex: fileIndex,
                        into: &index
                    )
                }
                lineStart = cursor + 1
            }
            cursor += 1
        }
    }

    private static func indexTokens(
        in bytes: [UInt8],
        start: Int,
        end: Int,
        fileIndex: Int,
        into index: inout [String: [Int]]
    ) {
        var tokenStart: Int?
        var position = start
        while position <= end {
            let byte: UInt8 = position < end ? bytes[position] : 0x20
            if isIdentifierByte(byte) {
                if tokenStart == nil { tokenStart = position }
                position += 1
                continue
            }
            if let tokenBegin = tokenStart {
                tokenStart = nil
                if tokenBegin < position {
                    let firstByte = bytes[tokenBegin]
                    // A declaration symbol name never starts with a digit;
                    // skipping numeric tokens avoids useless String allocations.
                    if firstByte < 48 || firstByte > 57 {
                        let token = String(decoding: bytes[tokenBegin..<position], as: UTF8.self)
                        if var existing = index[token] {
                            if existing.last != fileIndex {
                                existing.append(fileIndex)
                                index[token] = existing
                            }
                        } else {
                            index[token] = [fileIndex]
                        }
                    }
                }
            }
            position += 1
        }
    }

    @inline(__always)
    private static func isIdentifierByte(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57)
            || (byte >= 65 && byte <= 90)
            || (byte >= 97 && byte <= 122)
            || byte == 95
            || byte == 36
            || byte >= 0x80
    }

    var fileCount: Int { files.count }

    func path(at index: Int) -> String {
        files[index].path
    }

    func bytes(forPath path: String) -> [UInt8]? {
        guard let index = fileIndexByPath[path] else { return nil }
        return files[index].bytes
    }

    func text(forPath path: String) -> String? {
        guard let bytes = bytes(forPath: path) else { return nil }
        return String(bytes: bytes, encoding: .utf8)
    }

    func fileIndices(for name: String) -> [Int] {
        fileIndicesByName[name] ?? []
    }

    /// Byte-slice lookup table for active names. Avoids allocating a String
    /// for every token scanned in candidate files; only actual matches are
    /// converted back to their original name.
    private struct NameMatcher {
        let lookup: [ArraySlice<UInt8>: String]
        let lengths: Set<Int>
        let firstBytes: [Bool]

        init(names: Set<String>) {
            var lookup: [ArraySlice<UInt8>: String] = [:]
            var lengths = Set<Int>()
            var firstBytes = [Bool](repeating: false, count: 256)
            lookup.reserveCapacity(names.count)
            lengths.reserveCapacity(names.count)
            for name in names {
                let utf8 = Array(name.utf8)
                guard let first = utf8.first else { continue }
                lookup[utf8[...]] = name
                lengths.insert(utf8.count)
                firstBytes[Int(first)] = true
            }
            self.lookup = lookup
            self.lengths = lengths
            self.firstBytes = firstBytes
        }

        func matchedNames(in bytes: [UInt8], start: Int, end: Int) -> [String] {
            var matched: [String] = []
            var tokenStart: Int?
            var position = start
            while position <= end {
                let byte: UInt8 = position < end ? bytes[position] : 0x20
                if MergeSourceIndex.isIdentifierByte(byte) {
                    if tokenStart == nil { tokenStart = position }
                    position += 1
                    continue
                }
                if let tokenBegin = tokenStart {
                    tokenStart = nil
                    let length = position - tokenBegin
                    if lengths.contains(length), firstBytes[Int(bytes[tokenBegin])] {
                        if let name = lookup[bytes[tokenBegin..<position]], !matched.contains(name) {
                            matched.append(name)
                        }
                    }
                }
                position += 1
            }
            return matched.sorted()
        }
    }

    /// Returns exact line matches for the requested names restricted to the
    /// given candidate file indices. Each candidate file is tokenized once so
    /// multiple active names on the same line produce one combined match.
    func matches(
        for names: Set<String>,
        fileIndices: [Int]
    ) -> [MergeSourceMatch] {
        guard !names.isEmpty, !fileIndices.isEmpty else { return [] }
        let matcher = NameMatcher(names: names)
        var matches: [MergeSourceMatch] = []
        for fileIndex in fileIndices {
            guard fileIndex >= 0, fileIndex < files.count else { continue }
            let file = files[fileIndex]
            let bytes = file.bytes
            let lowerPath = file.path.lowercased()
            let hashComments = lowerPath.hasSuffix(".py") || lowerPath.hasSuffix(".pyi")
                || lowerPath.hasSuffix(".rb")
            let pythonFromImport = lowerPath.hasSuffix(".py") || lowerPath.hasSuffix(".pyi")
            var lineNumber = 1
            var lineStart = 0
            var cursor = 0
            let count = bytes.count
            while cursor <= count {
                if cursor == count || bytes[cursor] == 0x0A {
                    if !Self.shouldSkipLine(
                        bytes,
                        start: lineStart,
                        end: cursor,
                        hashComments: hashComments,
                        pythonFromImport: pythonFromImport
                    ) {
                        let matched = matcher.matchedNames(in: bytes, start: lineStart, end: cursor)
                        if !matched.isEmpty {
                            matches.append(MergeSourceMatch(
                                path: file.path,
                                line: lineNumber,
                                matchedNames: matched
                            ))
                        }
                    }
                    lineNumber += 1
                    lineStart = cursor + 1
                }
                cursor += 1
            }
        }
        return matches
    }
}
