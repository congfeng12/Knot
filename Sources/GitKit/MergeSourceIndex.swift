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

    static func load(
        repository: GitRepository,
        paths: [String],
        revision: String,
        maxFileBytes: Int,
        maxOutputBytes: Int,
        timeout: TimeInterval = 30
    ) async throws -> [Entry] {
        var validPaths: [String] = []
        validPaths.reserveCapacity(paths.count)
        var input = Data()
        for path in paths {
            guard !path.isEmpty,
                  !path.contains("\n"),
                  !path.contains("\u{0}") else { continue }
            validPaths.append(path)
            input.append(Data("\(revision):\(path)\n".utf8))
        }
        guard !validPaths.isEmpty else {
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
        byPath.reserveCapacity(validPaths.count)
        for path in validPaths {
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
            "ls-tree", "-r", "-z", "--name-only", revision,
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
        var paths: [String] = []
        for rawPath in listResult.stdout.split(separator: 0, omittingEmptySubsequences: true) {
            let path = String(decoding: rawPath, as: UTF8.self)
            guard !path.isEmpty,
                  !path.contains("\n"),
                  SourceReferenceParser.isAnalyzableFile(path: path) else { continue }
            paths.append(path)
        }
        guard !paths.isEmpty else {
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
            paths: paths,
            revision: revision,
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

    private static func indexIdentifiers(
        in bytes: [UInt8],
        fileIndex: Int,
        into index: inout [String: [Int]]
    ) {
        var seen = Set<String>()
        var tokenStart: Int?
        let count = bytes.count
        for position in 0...count {
            let byte: UInt8 = position < count ? bytes[position] : 0x20
            if isIdentifierByte(byte) {
                if tokenStart == nil { tokenStart = position }
                continue
            }
            guard let start = tokenStart else { continue }
            tokenStart = nil
            guard start < position else { continue }
            let token = String(decoding: bytes[start..<position], as: UTF8.self)
            guard seen.insert(token).inserted else { continue }
            index[token, default: []].append(fileIndex)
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

    /// Returns exact line matches for the requested names restricted to the
    /// given candidate file indices. Each candidate file is tokenized once so
    /// multiple active names on the same line produce one combined match.
    func matches(
        for names: Set<String>,
        fileIndices: [Int]
    ) -> [MergeSourceMatch] {
        guard !names.isEmpty, !fileIndices.isEmpty else { return [] }
        var matches: [MergeSourceMatch] = []
        for fileIndex in fileIndices {
            guard fileIndex >= 0, fileIndex < files.count else { continue }
            let file = files[fileIndex]
            let bytes = file.bytes
            var lineNumber = 1
            var lineStart = 0
            var cursor = 0
            let count = bytes.count
            while cursor <= count {
                if cursor == count || bytes[cursor] == 0x0A {
                    let matched = Self.matchedNames(
                        in: bytes,
                        range: lineStart..<cursor,
                        names: names
                    )
                    if !matched.isEmpty {
                        matches.append(MergeSourceMatch(
                            path: file.path,
                            line: lineNumber,
                            matchedNames: matched
                        ))
                    }
                    lineNumber += 1
                    lineStart = cursor + 1
                }
                cursor += 1
            }
        }
        return matches
    }

    private static func matchedNames(
        in bytes: [UInt8],
        range: Range<Int>,
        names: Set<String>
    ) -> [String] {
        var matched = Set<String>()
        var tokenStart: Int?
        var position = range.lowerBound
        while position < range.upperBound {
            let byte = bytes[position]
            if isIdentifierByte(byte) {
                if tokenStart == nil { tokenStart = position }
                position += 1
                continue
            }
            if let start = tokenStart {
                tokenStart = nil
                let token = String(decoding: bytes[start..<position], as: UTF8.self)
                if names.contains(token) {
                    matched.insert(token)
                }
            }
            position += 1
        }
        if let start = tokenStart {
            let token = String(decoding: bytes[start..<range.upperBound], as: UTF8.self)
            if names.contains(token) {
                matched.insert(token)
            }
        }
        return matched.sorted()
    }
}