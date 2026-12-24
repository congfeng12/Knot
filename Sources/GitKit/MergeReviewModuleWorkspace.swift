import Foundation

/// Role of a modified file inside a merge-review module. Used only for
/// deterministic reading order and summaries; the classification is heuristic
/// and never changes the underlying diff or reference analysis.
public enum MergeReviewModuleRole: String, Sendable, Hashable, CaseIterable {
    case entry
    case core
    case adapter
    case model
    case support

    /// Lower values are reviewed first.
    public var rank: Int {
        switch self {
        case .entry: return 0
        case .core: return 1
        case .adapter: return 2
        case .model: return 3
        case .support: return 4
        }
    }
}

/// A modified declaration (or file-level fallback) inside a module file.
public struct MergeReviewModuleSymbol: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let kind: MergeReferenceSymbol.Kind
    public let lineLabel: String?

    public init(
        id: String,
        name: String,
        kind: MergeReferenceSymbol.Kind,
        lineLabel: String?
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.lineLabel = lineLabel
    }

    public var isFileFallback: Bool { kind == .file || kind == .topLevel }
}

/// One compact diff line rendered inline in a module review card.
public struct MergeReviewModuleSnippetLine: Identifiable, Sendable, Equatable {
    public let id: String
    public let kind: DiffLine.Kind
    public let text: String
    public let oldLineNumber: Int?
    public let newLineNumber: Int?

    public init(
        id: String,
        kind: DiffLine.Kind,
        text: String,
        oldLineNumber: Int?,
        newLineNumber: Int?
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
    }
}

/// A bounded hunk excerpt attached to a module file card.
public struct MergeReviewModuleSnippet: Identifiable, Sendable, Equatable {
    public let id: String
    public let header: String
    public let section: String
    public let lines: [MergeReviewModuleSnippetLine]
    public let omittedLineCount: Int

    public init(
        id: String,
        header: String,
        section: String,
        lines: [MergeReviewModuleSnippetLine],
        omittedLineCount: Int
    ) {
        self.id = id
        self.header = header
        self.section = section
        self.lines = lines
        self.omittedLineCount = omittedLineCount
    }
}

/// One modified file in the module workspace.
public struct MergeReviewModuleFile: Identifiable, Sendable, Equatable {
    public let id: String
    public let file: FileDiff
    /// Primary path used by the reference analyzer (new path when present).
    public let filePath: String
    /// Display path shown in the existing diff UI (requires rename arrow).
    public let displayPath: String
    public let role: MergeReviewModuleRole
    public let modifiedSymbols: [MergeReviewModuleSymbol]
    public let snippets: [MergeReviewModuleSnippet]
    public let omittedHunkCount: Int
    public let omittedLineCount: Int
    public let modifiedCallerFiles: [String]
    public let unmodifiedCallerFiles: [String]
    public let descendantFileCount: Int

    public init(
        id: String,
        file: FileDiff,
        filePath: String,
        displayPath: String,
        role: MergeReviewModuleRole,
        modifiedSymbols: [MergeReviewModuleSymbol],
        snippets: [MergeReviewModuleSnippet],
        omittedHunkCount: Int,
        omittedLineCount: Int,
        modifiedCallerFiles: [String],
        unmodifiedCallerFiles: [String],
        descendantFileCount: Int
    ) {
        self.id = id
        self.file = file
        self.filePath = filePath
        self.displayPath = displayPath
        self.role = role
        self.modifiedSymbols = modifiedSymbols
        self.snippets = snippets
        self.omittedHunkCount = omittedHunkCount
        self.omittedLineCount = omittedLineCount
        self.modifiedCallerFiles = modifiedCallerFiles
        self.unmodifiedCallerFiles = unmodifiedCallerFiles
        self.descendantFileCount = descendantFileCount
    }

    /// Number of modified declarations (file-level fallback nodes excluded).
    public var modifiedDeclarationCount: Int {
        modifiedSymbols.filter { !$0.isFileFallback }.count
    }

    public var additions: Int { file.additions }
    public var removals: Int { file.removals }
}

/// A logical group of modified files in the merge-review module workspace.
public struct MergeReviewModule: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let files: [MergeReviewModuleFile]
    /// Distinct caller files outside this module that reference modified roots.
    public let modifiedCallerFiles: [String]
    public let unmodifiedCallerFiles: [String]

    public init(
        id: String,
        title: String,
        files: [MergeReviewModuleFile],
        modifiedCallerFiles: [String] = [],
        unmodifiedCallerFiles: [String] = []
    ) {
        self.id = id
        self.title = title
        self.files = files
        self.modifiedCallerFiles = modifiedCallerFiles
        self.unmodifiedCallerFiles = unmodifiedCallerFiles
    }

    public var modifiedDeclarationCount: Int {
        files.reduce(0) { $0 + $1.modifiedDeclarationCount }
    }

    public var additions: Int { files.reduce(0) { $0 + $1.additions } }
    public var removals: Int { files.reduce(0) { $0 + $1.removals } }

    public func fileCount(for role: MergeReviewModuleRole) -> Int {
        files.filter { $0.role == role }.count
    }
}

/// Aggregated output consumed by the module review workspace view.
public struct MergeReviewModuleWorkspace: Sendable, Equatable {
    public let modules: [MergeReviewModule]

    public init(modules: [MergeReviewModule]) {
        self.modules = modules
    }

    public var allFiles: [MergeReviewModuleFile] {
        modules.flatMap(\.files)
    }

    public var totalFileCount: Int { modules.reduce(0) { $0 + $1.files.count } }
    public var totalModifiedDeclarationCount: Int {
        modules.reduce(0) { $0 + $1.modifiedDeclarationCount }
    }
    public var totalAdditions: Int { modules.reduce(0) { $0 + $1.additions } }
    public var totalRemovals: Int { modules.reduce(0) { $0 + $1.removals } }
}

/// Builds a deterministic, AI-free module workspace from the merge diff and
/// optional local reference analysis. The builder never performs Git I/O.
public enum MergeReviewModuleBuilder {
    private struct JVMFileInfo {
        let prefix: [String]
        let packageDirs: [String]
    }

    private static let maxSnippetsPerFile = 2
    private static let maxSnippetLinesPerFile = 14
    private static let maxSnippetLineLength = 160

    /// Splits modified files into logical modules and prepares reading order,
    /// modified declarations, caller impact and bounded inline diff excerpts.
    public static func build(
        files: [FileDiff],
        analysis: MergeReferenceAnalysis? = nil
    ) -> MergeReviewModuleWorkspace {
        guard !files.isEmpty else {
            return MergeReviewModuleWorkspace(modules: [])
        }

        let jvmInfos: [String: JVMFileInfo] = Dictionary(
            uniqueKeysWithValues: files.compactMap { file in
                let path = primaryPath(file)
                guard let info = jvmInfo(for: path) else { return nil }
                return (path, info)
            }
        )
        let commonPackagePrefix = commonPrefix(Array(jvmInfos.values).map(\.packageDirs))
        let rootPrefixes = Set(jvmInfos.values.map { $0.prefix.joined(separator: "/") })
        let multipleRoots = rootPrefixes.count > 1

        var moduleFiles: [String: [FileDiff]] = [:]
        var moduleTitles: [String: String] = [:]
        var moduleKeysByFile: [String: String] = [:]

        for file in files {
            let path = primaryPath(file)
            let assignment = moduleAssignment(
                path: path,
                jvmInfo: jvmInfos[path],
                commonPackagePrefix: commonPackagePrefix,
                includeRoot: multipleRoots
            )
            moduleFiles[assignment.key, default: []].append(file)
            moduleTitles[assignment.key] = assignment.title
            moduleKeysByFile[path] = assignment.key
        }

        let modifiedPaths = Set(files.map(primaryPath))
        let symbolsByFile = modifiedSymbolsByFile(analysis: analysis, files: files)
        let callerMaps = directCallerFilesByFile(
            analysis: analysis,
            files: files,
            modifiedPaths: modifiedPaths
        )
        let descendantCounts = descendantFileCounts(analysis: analysis)

        var edgesFromFile: [String: Set<String>] = [:]
        var edgesToFile: [String: Set<String>] = [:]
        if let analysis {
            for edge in analysis.fileTopology.edges where edge.fromFile != edge.toFile {
                edgesFromFile[edge.fromFile, default: []].insert(edge.toFile)
                edgesToFile[edge.toFile, default: []].insert(edge.fromFile)
            }
        }

        var modules: [MergeReviewModule] = []
        modules.reserveCapacity(moduleFiles.count)
        for (key, moduleFileDiffs) in moduleFiles {
            let modulePathSet = Set(moduleFileDiffs.map(primaryPath))
            var moduleCallerModified = Set<String>()
            var moduleCallerUnmodified = Set<String>()

            var builtFiles: [MergeReviewModuleFile] = []
            builtFiles.reserveCapacity(moduleFileDiffs.count)
            for file in moduleFileDiffs {
                let path = primaryPath(file)
                let symbols = symbolsByFile[path] ?? []
                let baseRole = role(for: path)
                let role: MergeReviewModuleRole
                if baseRole == .core,
                   !(edgesToFile[path] ?? []).isEmpty,
                   (edgesFromFile[path] ?? []).isEmpty {
                    role = .adapter
                } else {
                    role = baseRole
                }
                let callers = callerMaps[path] ?? (modified: [], unmodified: [])
                let (snippets, omittedHunks, omittedLines) = makeSnippets(for: file)
                let filePathDisplay = displayPath(for: file)
                let built = MergeReviewModuleFile(
                    id: file.id,
                    file: file,
                    filePath: path,
                    displayPath: filePathDisplay,
                    role: role,
                    modifiedSymbols: symbols,
                    snippets: snippets,
                    omittedHunkCount: omittedHunks,
                    omittedLineCount: omittedLines,
                    modifiedCallerFiles: callers.modified,
                    unmodifiedCallerFiles: callers.unmodified,
                    descendantFileCount: descendantCounts[path] ?? 0
                )
                builtFiles.append(built)

                for caller in callers.modified where !modulePathSet.contains(caller) {
                    moduleCallerModified.insert(caller)
                }
                for caller in callers.unmodified where !modulePathSet.contains(caller) {
                    moduleCallerUnmodified.insert(caller)
                }
            }

            builtFiles.sort { lhs, rhs in
                if lhs.role.rank != rhs.role.rank {
                    return lhs.role.rank < rhs.role.rank
                }
                if lhs.modifiedDeclarationCount != rhs.modifiedDeclarationCount {
                    return lhs.modifiedDeclarationCount > rhs.modifiedDeclarationCount
                }
                let order = lhs.displayPath.localizedStandardCompare(rhs.displayPath)
                if order != .orderedSame { return order == .orderedAscending }
                return lhs.id < rhs.id
            }

            let title = moduleTitles[key] ?? normalizedBucketTitle(key)
            let module = MergeReviewModule(
                id: key,
                title: title,
                files: builtFiles,
                modifiedCallerFiles: moduleCallerModified.sorted(),
                unmodifiedCallerFiles: moduleCallerUnmodified.sorted()
            )
            modules.append(module)
        }

        modules.sort { lhs, rhs in
            let leftRank = lhs.files.map(\.role.rank).min() ?? Int.max
            let rightRank = rhs.files.map(\.role.rank).min() ?? Int.max
            if leftRank != rightRank { return leftRank < rightRank }
            if lhs.modifiedDeclarationCount != rhs.modifiedDeclarationCount {
                return lhs.modifiedDeclarationCount > rhs.modifiedDeclarationCount
            }
            if lhs.additions + lhs.removals != rhs.additions + rhs.removals {
                return lhs.additions + lhs.removals > rhs.additions + rhs.removals
            }
            let order = lhs.title.localizedStandardCompare(rhs.title)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.id < rhs.id
        }

        return MergeReviewModuleWorkspace(modules: modules)
    }

    // MARK: - Path/module assignment

    private static func primaryPath(_ file: FileDiff) -> String {
        file.newPath.isEmpty ? file.oldPath : file.newPath
    }

    private static func displayPath(for file: FileDiff) -> String {
        file.displayPath
    }

    private static func jvmInfo(for path: String) -> JVMFileInfo? {
        let components = path.split(separator: "/").map(String.init)
        guard components.count >= 4 else { return nil }
        for index in 0..<(components.count - 3) where components[index] == "src" {
            let scope = components[index + 1]
            let language = components[index + 2]
            guard scope == "main" || scope == "test",
                  ["java", "kotlin", "scala"].contains(language) else { continue }
            let packageStart = index + 3
            let packageEnd = max(packageStart, components.count - 1)
            return JVMFileInfo(
                prefix: Array(components[..<index]),
                packageDirs: Array(components[packageStart..<packageEnd])
            )
        }
        return nil
    }

    private static func commonPrefix(_ arrays: [[String]]) -> [String] {
        guard var prefix = arrays.first else { return [] }
        for array in arrays.dropFirst() {
            var count = 0
            while count < prefix.count, count < array.count, prefix[count] == array[count] {
                count += 1
            }
            prefix = Array(prefix.prefix(count))
            if prefix.isEmpty { return [] }
        }
        return prefix
    }

    private static func moduleAssignment(
        path: String,
        jvmInfo: JVMFileInfo?,
        commonPackagePrefix: [String],
        includeRoot: Bool
    ) -> (key: String, title: String) {
        if let jvmInfo {
            var remainder = Array(jvmInfo.packageDirs.dropFirst(commonPackagePrefix.count))
            if remainder.first == "src" {
                remainder.removeFirst()
            }
            if let first = remainder.first,
               ["com", "org", "io", "net", "cn"].contains(first),
               remainder.count > 1 {
                remainder.removeFirst()
            }
            let bucket = remainder.first
                ?? jvmInfo.packageDirs.last
                ?? jvmInfo.prefix.last
                ?? "source"
            let rootKey = jvmInfo.prefix.joined(separator: "/")
            let key = rootKey.isEmpty ? "jvm|\(bucket.lowercased())" : "jvm|\(rootKey)|\(bucket.lowercased())"
            let bucketTitle = friendlyBucketTitle(bucket)
            let rootName = includeRoot && !rootKey.isEmpty
                ? (jvmInfo.prefix.last ?? rootKey)
                : ""
            let title = rootName.isEmpty ? bucketTitle : "\(rootName) / \(bucketTitle)"
            return (key, title)
        }

        let components = path.split(separator: "/").map(String.init)
        let fileName = components.last ?? path
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext == "sql" {
            return ("support|sql", L10nFreeTitles.sql)
        }
        if components.contains(where: { $0.lowercased() == "tests" || $0.lowercased() == "test" }), components.count > 1 {
            return ("support|tests", L10nFreeTitles.tests)
        }
        let bucket: String
        if let sourcesIndex = components.firstIndex(of: "Sources"), sourcesIndex + 1 < components.count {
            bucket = components[sourcesIndex + 1]
        } else if components.count >= 2 {
            bucket = components[0]
        } else {
            bucket = "root"
        }
        return ("path|\(bucket.lowercased())", friendlyBucketTitle(bucket))
    }

    private static func friendlyBucketTitle(_ raw: String) -> String {
        switch raw.lowercased() {
        case "api": return "API / 接口"
        case "task": return "任务与项目分组"
        case "tasks": return "任务与项目分组"
        case "excel": return "导出与报表"
        case "replay": return "Replay 回放"
        case "fqb": return "FQB 看板"
        case "dingapp": return "卡片与消息"
        case "chat": return "群聊"
        case "center": return "调度与通知"
        case "setting": return "设置与配置"
        case "settings": return "设置与配置"
        case "controller": return "控制器"
        case "service": return "服务"
        case "model": return "模型"
        case "entity": return "实体"
        case "data": return "数据模型"
        case "config": return "配置"
        case "sql": return L10nFreeTitles.sql
        case "tests": return L10nFreeTitles.tests
        case "root": return "根目录"
        default:
            return raw
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "-", with: " ")
        }
    }

    private static func normalizedBucketTitle(_ key: String) -> String {
        let raw = key.split(separator: "|").last.map(String.init) ?? key
        return friendlyBucketTitle(raw)
    }

    // MARK: - Roles

    private static func role(for path: String) -> MergeReviewModuleRole {
        let lower = path.lowercased()
        let fileName = (path as NSString).lastPathComponent
        let lowerName = fileName.lowercased()
        let ext = (fileName as NSString).pathExtension.lowercased()
        let components = lower.split(separator: "/").map(String.init)

        if lower.contains("/src/test/")
            || components.contains("tests")
            || components.contains("test")
            || lowerName.hasSuffix("test.java")
            || lowerName.hasSuffix("tests.swift")
            || lowerName.hasSuffix("spec.swift")
            || ext == "sql"
            || ext == "md" {
            return .support
        }

        if components.contains("api")
            || components.contains("controller")
            || components.contains("controllers")
            || components.contains("endpoint")
            || components.contains("endpoints")
            || components.contains("resource")
            || components.contains("resources")
            || components.contains("init")
            || lowerName.contains("controller")
            || lowerName.contains("resource")
            || lowerName.contains("endpoint")
            || lowerName.contains("init")
            || lowerName.hasSuffix("response.java")
            || lowerName.hasSuffix("request.java") {
            return .entry
        }

        if components.contains("model")
            || components.contains("models")
            || components.contains("entity")
            || components.contains("entities")
            || components.contains("enums")
            || components.contains("enum")
            || components.contains("setting")
            || components.contains("settings")
            || components.contains("config")
            || components.contains("data")
            || components.contains("dto")
            || components.contains("vo")
            || lowerName.contains("model")
            || lowerName.contains("entity")
            || lowerName.contains("param")
            || lowerName.contains("options")
            || lowerName.contains("setting")
            || lowerName.contains("dto")
            || lowerName.contains("vo.java")
            || lowerName.hasSuffix("view.java")
            || lowerName.hasSuffix("enum.java") {
            return .model
        }

        return .core
    }

    // MARK: - Modified symbols

    private static func modifiedSymbolsByFile(
        analysis: MergeReferenceAnalysis?,
        files: [FileDiff]
    ) -> [String: [MergeReviewModuleSymbol]] {
        guard let analysis else { return [:] }
        let rootSymbols: [MergeReferenceSymbol]
        if !analysis.modifiedSymbols.isEmpty {
            rootSymbols = analysis.modifiedSymbols
        } else {
            let nodesByID = Dictionary(
                uniqueKeysWithValues: analysis.tree.nodes.map { ($0.id, $0) }
            )
            rootSymbols = analysis.tree.rootIDs.compactMap { rootID in
                guard let node = nodesByID[rootID], node.parentID == nil else { return nil }
                return node.symbol
            }
        }
        var result: [String: [MergeReviewModuleSymbol]] = [:]
        var seenIDs = Set<String>()
        for symbol in rootSymbols where symbol.isModified {
            guard seenIDs.insert(symbol.id).inserted else { continue }
            let displayName = symbol.kind == .file ? L10nFreeTitles.fileFallback : symbol.name
            let item = MergeReviewModuleSymbol(
                id: symbol.id,
                name: displayName,
                kind: symbol.kind,
                lineLabel: symbol.lineLabel
            )
            result[symbol.filePath, default: []].append(item)
        }
        for key in result.keys {
            result[key]?.sort { lhs, rhs in
                let leftLine = lhs.lineLabel.flatMap { Int($0.split(separator: "-").first ?? "") } ?? Int.max
                let rightLine = rhs.lineLabel.flatMap { Int($0.split(separator: "-").first ?? "") } ?? Int.max
                if leftLine != rightLine { return leftLine < rightLine }
                let order = lhs.name.localizedStandardCompare(rhs.name)
                if order != .orderedSame { return order == .orderedAscending }
                return lhs.id < rhs.id
            }
        }
        return result
    }

    private enum L10nFreeTitles {
        static let sql = "数据库迁移"
        static let tests = "测试"
        static let fileFallback = "文件级修改"
    }

    // MARK: - Callers

    private static func directCallerFilesByFile(
        analysis: MergeReferenceAnalysis?,
        files: [FileDiff],
        modifiedPaths: Set<String>
    ) -> [String: (modified: [String], unmodified: [String])] {
        guard let analysis else { return [:] }
        let nodesByID = Dictionary(
            uniqueKeysWithValues: analysis.tree.nodes.map { ($0.id, $0) }
        )
        var modifiedCallers: [String: Set<String>] = [:]
        var unmodifiedCallers: [String: Set<String>] = [:]
        for rootID in analysis.tree.rootIDs {
            guard let rootNode = nodesByID[rootID] else { continue }
            let rootPath = rootNode.symbol.filePath
            for childID in rootNode.childrenIDs {
                guard let child = nodesByID[childID] else { continue }
                let callerPath = child.symbol.filePath
                guard !callerPath.isEmpty, callerPath != rootPath else { continue }
                if modifiedPaths.contains(callerPath) {
                    modifiedCallers[rootPath, default: []].insert(callerPath)
                } else {
                    unmodifiedCallers[rootPath, default: []].insert(callerPath)
                }
            }
        }
        let allPaths = Set(files.map(primaryPath))
        var result: [String: (modified: [String], unmodified: [String])] = [:]
        for path in allPaths {
            result[path] = (
                modifiedCallers[path, default: []].sorted(),
                unmodifiedCallers[path, default: []].sorted()
            )
        }
        return result
    }

    private static func descendantFileCounts(analysis: MergeReferenceAnalysis?) -> [String: Int] {
        guard let analysis else { return [:] }
        return Dictionary(
            uniqueKeysWithValues: analysis.fileTopology.nodes.map {
                ($0.filePath, $0.descendantFileCount)
            }
        )
    }

    // MARK: - Snippets

    private static func makeSnippets(
        for file: FileDiff
    ) -> (snippets: [MergeReviewModuleSnippet], omittedHunks: Int, omittedLines: Int) {
        guard file.kind == .text, !file.hunks.isEmpty else {
            return ([], 0, 0)
        }
        var snippets: [MergeReviewModuleSnippet] = []
        var linesLeft = maxSnippetLinesPerFile
        var omittedHunks = 0
        var omittedLines = 0
        for (hunkIndex, hunk) in file.hunks.enumerated() {
            if snippets.count >= maxSnippetsPerFile || linesLeft <= 0 {
                omittedHunks += file.hunks.count - hunkIndex
                for remaining in file.hunks[hunkIndex...] {
                    omittedLines += remaining.lines.count
                }
                break
            }
            let takeCount = min(hunk.lines.count, linesLeft)
            let takeLines = Array(hunk.lines.prefix(takeCount))
            let snippetLines = takeLines.enumerated().map { lineIndex, line in
                let text = line.text.count > maxSnippetLineLength
                    ? String(line.text.prefix(maxSnippetLineLength)) + "…"
                    : line.text
                return MergeReviewModuleSnippetLine(
                    id: "\(hunkIndex):\(lineIndex)",
                    kind: line.kind,
                    text: text,
                    oldLineNumber: line.oldLineNumber,
                    newLineNumber: line.newLineNumber
                )
            }
            let omittedInHunk = hunk.lines.count - takeCount
            if omittedInHunk > 0 {
                omittedLines += omittedInHunk
            }
            snippets.append(
                MergeReviewModuleSnippet(
                    id: "\(file.id)#hunk\(hunkIndex)",
                    header: hunk.header,
                    section: hunk.section,
                    lines: snippetLines,
                    omittedLineCount: omittedInHunk
                )
            )
            linesLeft -= takeCount
            if takeCount < hunk.lines.count, hunkIndex + 1 < file.hunks.count {
                omittedHunks += file.hunks.count - hunkIndex - 1
                for remaining in file.hunks[(hunkIndex + 1)...] {
                    omittedLines += remaining.lines.count
                }
                break
            }
        }
        return (snippets, omittedHunks, omittedLines)
    }
}
