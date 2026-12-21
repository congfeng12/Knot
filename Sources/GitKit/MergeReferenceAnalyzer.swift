import Foundation

public extension GitRepository {
    /// Analyzes a merge review diff to find modified methods/declarations, their
    /// inbound reference hierarchy across the source snapshot, and a file-level
    /// reference topology between modified files. Statically derived and
    /// read-only; no AI request is made.
    func mergeReferenceAnalysis(
        for review: MergeReviewDiff,
        maxDepth: Int = 16
    ) async throws -> MergeReferenceAnalysis {
        let analyzer = MergeReferenceAnalyzer(repository: self)
        return try await analyzer.analyze(review: review, maxDepth: maxDepth)
    }
}

/// Static source analyzer behind the AI-assisted merge-review reference tree.
///
/// It combines hunk-to-declaration mapping with bounded `git grep` reference
/// traversal. All Git reads run through the repository executor; the analyzer
/// is an actor because caches and truncation state are per-analysis mutable.
actor MergeReferenceAnalyzer {
    static let defaultMaxDepth = 16
    static let maxReferenceDepth = 64
    static let maxModifiedFiles = 500
    static let maxTreeSymbols = 1_500
    static let maxTreeNodes = 1_500
    static let maxTreeEdges = 3_500
    static let maxFileTopologyNodes = 120
    static let maxFileTopologyEdges = 320
    static let maxDeclaringFilesPerName = 64
    static let maxTopologyScanOperations = 1_000_000
    static let maxGrepNamesPerCall = 18
    static let maxGrepOutputBytes = 4_000_000
    static let maxFileBytes = 1_500_000
    static let maxGrepMatchesPerScan = 18_000
    static let maxParsedCacheBytes = 64 * 1024 * 1024

    private let repository: GitRepository
    private var parsedCache: [String: SourceReferenceParser.ParsedFile] = [:]
    private var parsedCacheBytes = 0
    private var missingParsed: Set<String> = []
    private var isTruncated = false
    /// Stops the reference BFS when a global budget is exhausted. Per-file
    /// skips (for example an oversized source file) only report truncation and
    /// must not abort traversal of the remaining files.
    private var stopTraversal = false

    init(repository: GitRepository) {
        self.repository = repository
    }

    /// Index-based edge key used while scanning modified files. Integer keys
    /// avoid repeated String hashing in the topology inner loop.
    struct FileEdgeIndex: Hashable {
        let from: Int
        let to: Int
    }

    struct GrepMatch: Hashable {
        let path: String
        let line: Int
    }

    func analyze(
        review: MergeReviewDiff,
        maxDepth: Int = 16
    ) async throws -> MergeReferenceAnalysis {
        parsedCache.removeAll()
        parsedCacheBytes = 0
        missingParsed.removeAll()
        isTruncated = false
        stopTraversal = false

        let depthLimit = min(max(maxDepth, 0), Self.maxReferenceDepth)
        let sourceRevision = review.sourceOID
        let baseRevision = review.mergeBase ?? review.targetOID

        var modifiedFiles = review.files
        if modifiedFiles.count > Self.maxModifiedFiles {
            modifiedFiles = Array(
                modifiedFiles.sorted { lhs, rhs in
                    let lhsCode = SourceReferenceParser.isAnalyzableFile(path: Self.primaryPath(lhs))
                    let rhsCode = SourceReferenceParser.isAnalyzableFile(path: Self.primaryPath(rhs))
                    if lhsCode != rhsCode { return lhsCode }
                    return Self.primaryPath(lhs).localizedStandardCompare(Self.primaryPath(rhs)) == .orderedAscending
                }.prefix(Self.maxModifiedFiles)
            )
            isTruncated = true
        }

        let modifiedPaths = Set(modifiedFiles.map { Self.primaryPath($0) })
        var symbolsByID: [String: MergeReferenceSymbol] = [:]
        var rootOrder: [String] = []
        var rootIDByCanonical: [String: String] = [:]

        func addRootSymbol(
            filePath: String,
            declaration: SourceReferenceParser.Declaration,
            displayName: String? = nil
        ) {
            let name = declaration.name
            guard !name.isEmpty else { return }
            let canonical = "\(filePath)|\(declaration.kind.rawValue)|\(name)|\(declaration.signature)"
            if rootIDByCanonical[canonical] != nil { return }
            let id = Self.symbolID(
                filePath: filePath,
                kind: declaration.kind,
                name: name,
                startLine: declaration.startLine
            )
            guard symbolsByID[id] == nil else {
                rootIDByCanonical[canonical] = id
                return
            }
            guard symbolsByID.count < Self.maxTreeSymbols else {
                isTruncated = true
                stopTraversal = true
                return
            }
            let symbol = MergeReferenceSymbol(
                id: id,
                filePath: filePath,
                name: name,
                kind: declaration.kind,
                startLine: declaration.startLine,
                endLine: declaration.endLine,
                isModified: true,
                isInModifiedFile: true
            )
            symbolsByID[id] = symbol
            rootIDByCanonical[canonical] = id
            rootOrder.append(id)
        }

        func addFileRootSymbol(filePath: String) {
            let canonical = "\(filePath)|file|file"
            if rootIDByCanonical[canonical] != nil { return }
            let id = "file#\(filePath)"
            if let existing = symbolsByID[id] {
                rootIDByCanonical[canonical] = existing.id
                return
            }
            guard symbolsByID.count < Self.maxTreeSymbols else {
                isTruncated = true
                stopTraversal = true
                return
            }
            let symbol = MergeReferenceSymbol(
                id: id,
                filePath: filePath,
                name: (filePath as NSString).lastPathComponent,
                kind: .file,
                startLine: nil,
                endLine: nil,
                isModified: true,
                isInModifiedFile: true
            )
            symbolsByID[id] = symbol
            rootOrder.append(id)
            rootIDByCanonical[canonical] = id
        }

        // MARK: Modified declaration extraction
        for file in modifiedFiles {
            if stopTraversal { break }
            try Task.checkCancellation()
            let sourcePath = Self.primaryPath(file)
            let oldPath = file.oldPath.isEmpty ? sourcePath : file.oldPath

            guard Self.isTextFile(file), SourceReferenceParser.isAnalyzableFile(path: sourcePath) else {
                addFileRootSymbol(filePath: sourcePath)
                continue
            }

            let sourceParsed: SourceReferenceParser.ParsedFile?
            if file.isDeletedFile {
                sourceParsed = nil
            } else {
                sourceParsed = try await loadParsedFile(path: sourcePath, revision: sourceRevision)
            }

            var oldParsed: SourceReferenceParser.ParsedFile?
            if !file.isNewFile {
                oldParsed = try await loadParsedFile(path: oldPath, revision: baseRevision)
            }

            var newLineNumbers: [Int] = []
            var oldLineNumbers: [Int] = []
            for hunk in file.hunks {
                for line in hunk.lines {
                    switch line.kind {
                    case .addition:
                        if let number = line.newLineNumber { newLineNumbers.append(number) }
                    case .deletion:
                        if let number = line.oldLineNumber { oldLineNumbers.append(number) }
                    case .context:
                        break
                    }
                }
            }

            var unmappedChange = false
            var mappedAny = false
            for line in newLineNumbers {
                if stopTraversal { break }
                if let declaration = sourceParsed?.enclosingDeclaration(line: line) {
                    addRootSymbol(filePath: sourcePath, declaration: declaration)
                    mappedAny = true
                } else {
                    unmappedChange = true
                }
            }
            for line in oldLineNumbers {
                if stopTraversal { break }
                if let declaration = oldParsed?.enclosingDeclaration(line: line) {
                    addRootSymbol(filePath: sourcePath, declaration: declaration)
                    mappedAny = true
                } else {
                    unmappedChange = true
                }
            }

            if newLineNumbers.isEmpty && oldLineNumbers.isEmpty {
                unmappedChange = true
            }
            if unmappedChange || !mappedAny {
                addFileRootSymbol(filePath: sourcePath)
            }
        }

        rootOrder.sort { lhs, rhs in
            guard let left = symbolsByID[lhs], let right = symbolsByID[rhs] else {
                return lhs < rhs
            }
            let pathOrder = left.filePath.localizedStandardCompare(right.filePath)
            if pathOrder != .orderedSame { return pathOrder == .orderedAscending }
            let leftLine = left.startLine ?? Int.max
            let rightLine = right.startLine ?? Int.max
            if leftLine != rightLine { return leftLine < rightLine }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
        let rootIDs = rootOrder
        let modifiedRootIDs = Set(rootIDs)

        // MARK: Inbound reference traversal
        var callersByCallee: [String: [String]] = [:]
        var edgeSeen = Set<String>()
        var discoveredDepth: [String: Int] = [:]
        for rootID in rootIDs where Self.isSearchable(symbolsByID[rootID]?.kind) {
            discoveredDepth[rootID] = 0
        }

        var frontier = rootIDs.filter { Self.isSearchable(symbolsByID[$0]?.kind) }
        var currentDepth = 0
        while !frontier.isEmpty, currentDepth < depthLimit, !stopTraversal {
            try Task.checkCancellation()
            let nextDepth = currentDepth + 1
            var namesToSymbols: [String: [String]] = [:]
            for symbolID in frontier {
                guard let symbol = symbolsByID[symbolID], Self.isSearchable(symbol.kind) else { continue }
                guard !symbol.name.isEmpty else { continue }
                namesToSymbols[symbol.name, default: []].append(symbolID)
            }
            guard !namesToSymbols.isEmpty else { break }
            let uniqueNames = namesToSymbols.keys.sorted()
            var discoveredThisLevel: [String] = []
            var discoveredSet = Set<String>()
            var matchBudget = Self.maxGrepMatchesPerScan

            for batchStart in stride(from: 0, to: uniqueNames.count, by: Self.maxGrepNamesPerCall) {
                try Task.checkCancellation()
                let batchEnd = min(batchStart + Self.maxGrepNamesPerCall, uniqueNames.count)
                let batch = Array(uniqueNames[batchStart..<batchEnd])
                let matches = try await grepReferences(names: batch, revision: sourceRevision)
                for match in matches {
                    if matchBudget <= 0 {
                        isTruncated = true
                        stopTraversal = true
                        break
                    }
                    matchBudget -= 1
                    guard SourceReferenceParser.isAnalyzableFile(path: match.path) else { continue }
                    guard let parsed = try await loadParsedFile(path: match.path, revision: sourceRevision) else {
                        continue
                    }
                    guard match.line >= 1, match.line <= parsed.sanitizedLines.count else { continue }
                    let sanitizedLine = parsed.sanitizedLines[match.line - 1]
                    if SourceReferenceParser.isImportOrPackageLine(sanitizedLine) {
                        continue
                    }
                    let tokens = SourceReferenceParser.identifiers(in: sanitizedLine)
                    guard !tokens.isEmpty else { continue }
                    let matchedNames = tokens.filter { namesToSymbols[$0] != nil }
                    guard !matchedNames.isEmpty else { continue }
                    let enclosing = parsed.enclosingDeclaration(line: match.line)
                    for token in matchedNames.sorted() {
                        guard let allCalleeIDs = namesToSymbols[token] else { continue }
                        let calleeIDs = Self.resolvedCalleeIDs(
                            allCalleeIDs,
                            token: token,
                            callerPath: match.path,
                            callerDeclaresName: parsed.declarationNames.contains(token),
                            enclosing: enclosing,
                            symbolsByID: symbolsByID
                        )
                        for calleeID in calleeIDs {
                            if let enclosing {
                                if enclosing.startLine == match.line, enclosing.name == token {
                                    // Declaration header/definition of the same
                                    // name is not a reference site.
                                    continue
                                }
                            }
                            let callerSymbol: MergeReferenceSymbol
                            if let enclosing {
                                let callerID = Self.symbolID(
                                    filePath: match.path,
                                    kind: enclosing.kind,
                                    name: enclosing.name,
                                    startLine: enclosing.startLine
                                )
                                if callerID == calleeID { continue }
                                if let existing = symbolsByID[callerID] {
                                    callerSymbol = existing
                                } else {
                                    if symbolsByID.count >= Self.maxTreeSymbols {
                                        isTruncated = true
                                        stopTraversal = true
                                        continue
                                    }
                                    let symbol = MergeReferenceSymbol(
                                        id: callerID,
                                        filePath: match.path,
                                        name: enclosing.name,
                                        kind: enclosing.kind,
                                        startLine: enclosing.startLine,
                                        endLine: enclosing.endLine,
                                        isModified: modifiedRootIDs.contains(callerID),
                                        isInModifiedFile: modifiedPaths.contains(match.path)
                                    )
                                    symbolsByID[callerID] = symbol
                                    callerSymbol = symbol
                                }
                            } else {
                                let callerID = "top#\(match.path)"
                                if let existing = symbolsByID[callerID] {
                                    callerSymbol = existing
                                } else {
                                    if symbolsByID.count >= Self.maxTreeSymbols {
                                        isTruncated = true
                                        stopTraversal = true
                                        continue
                                    }
                                    let symbol = MergeReferenceSymbol(
                                        id: callerID,
                                        filePath: match.path,
                                        name: "top-level",
                                        kind: .topLevel,
                                        startLine: nil,
                                        endLine: nil,
                                        isModified: false,
                                        isInModifiedFile: modifiedPaths.contains(match.path)
                                    )
                                    symbolsByID[callerID] = symbol
                                    callerSymbol = symbol
                                }
                            }
                            let edgeKey = "\(calleeID)->\(callerSymbol.id)"
                            if edgeSeen.insert(edgeKey).inserted {
                                if edgeSeen.count > Self.maxTreeEdges {
                                    isTruncated = true
                                    stopTraversal = true
                                    break
                                }
                                callersByCallee[calleeID, default: []].append(callerSymbol.id)
                            }
                            if discoveredDepth[callerSymbol.id] == nil,
                               Self.isSearchable(callerSymbol.kind),
                               nextDepth <= depthLimit {
                                discoveredDepth[callerSymbol.id] = nextDepth
                                if discoveredSet.insert(callerSymbol.id).inserted {
                                    discoveredThisLevel.append(callerSymbol.id)
                                }
                            }
                        }
                        if stopTraversal { break }
                    }
                    if stopTraversal { break }
                }
                if stopTraversal { break }
            }
            frontier = discoveredThisLevel
            currentDepth = nextDepth
        }

        // MARK: Build multi-level reference tree
        let tree = buildTree(
            rootIDs: rootIDs,
            symbolsByID: symbolsByID,
            callersByCallee: callersByCallee,
            depthLimit: depthLimit
        )

        // MARK: Build file-level topology
        let topology = try await buildFileTopology(
            modifiedFiles: modifiedFiles,
            rootIDs: rootIDs,
            symbolsByID: symbolsByID,
            sourceRevision: sourceRevision
        )

        return MergeReferenceAnalysis(
            tree: tree,
            fileTopology: topology,
            modifiedFileCount: modifiedFiles.count,
            isTruncated: isTruncated || tree.isTruncated || topology.isTruncated
        )
    }

    // MARK: - Tree construction

    private func buildTree(
        rootIDs: [String],
        symbolsByID: [String: MergeReferenceSymbol],
        callersByCallee: [String: [String]],
        depthLimit: Int
    ) -> MergeReferenceTree {
        var nodesByID: [String: MergeReferenceTreeNode] = [:]
        var preorderIDs: [String] = []
        var rootIDsOut: [String] = []
        var maxDepthSeen = 0
        var treeTruncated = false
        var budget = Self.maxTreeNodes

        func sortedCallers(for symbolID: String) -> [String] {
            let callers = callersByCallee[symbolID] ?? []
            return callers.sorted { lhs, rhs in
                guard let left = symbolsByID[lhs], let right = symbolsByID[rhs] else {
                    return lhs < rhs
                }
                if left.isModified != right.isModified { return left.isModified }
                let pathOrder = left.filePath.localizedStandardCompare(right.filePath)
                if pathOrder != .orderedSame { return pathOrder == .orderedAscending }
                let leftLine = left.startLine ?? Int.max
                let rightLine = right.startLine ?? Int.max
                if leftLine != rightLine { return leftLine < rightLine }
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
        }

        func build(
            symbolID: String,
            pathID: String,
            parentID: String?,
            depth: Int,
            ancestors: Set<String>
        ) -> (files: Set<String>, nodeCount: Int) {
            guard let symbol = symbolsByID[symbolID] else { return ([], 0) }
            preorderIDs.append(pathID)
            maxDepthSeen = max(maxDepthSeen, depth)
            var childIDs: [String] = []
            var descendantFiles = Set<String>()
            var descendantNodeCount = 0

            if depth < depthLimit {
                let callers = sortedCallers(for: symbolID)
                for (index, callerID) in callers.enumerated() {
                    guard !ancestors.contains(callerID),
                          let callerSymbol = symbolsByID[callerID] else {
                        continue
                    }
                    if budget <= 0 {
                        treeTruncated = true
                        break
                    }
                    budget -= 1
                    let childPathID = "\(pathID).c\(index)"
                    var nextAncestors = ancestors
                    nextAncestors.insert(symbolID)
                    let result = build(
                        symbolID: callerID,
                        pathID: childPathID,
                        parentID: pathID,
                        depth: depth + 1,
                        ancestors: nextAncestors
                    )
                    childIDs.append(childPathID)
                    descendantFiles.insert(callerSymbol.filePath)
                    descendantFiles.formUnion(result.files)
                    descendantNodeCount += 1 + result.nodeCount
                }
            }

            let descendantFileCount = descendantFiles.subtracting([symbol.filePath]).count
            let node = MergeReferenceTreeNode(
                id: pathID,
                symbol: symbol,
                parentID: parentID,
                depth: depth,
                childrenIDs: childIDs,
                directChildCount: childIDs.count,
                descendantFileCount: descendantFileCount,
                descendantNodeCount: descendantNodeCount
            )
            nodesByID[pathID] = node
            return (descendantFiles, descendantNodeCount)
        }

        let orderedRootIDs: [String]
        if rootIDs.count <= 200 {
            let reachCounts = Dictionary(uniqueKeysWithValues: rootIDs.map { rootID in
                (rootID, Self.reachableCallerCount(
                    from: rootID,
                    callersByCallee: callersByCallee,
                    limit: 500
                ))
            })
            orderedRootIDs = rootIDs.sorted { lhs, rhs in
                let lhsReach = reachCounts[lhs] ?? 0
                let rhsReach = reachCounts[rhs] ?? 0
                if lhsReach != rhsReach { return lhsReach > rhsReach }
                guard let left = symbolsByID[lhs], let right = symbolsByID[rhs] else {
                    return lhs < rhs
                }
                let pathOrder = left.filePath.localizedStandardCompare(right.filePath)
                if pathOrder != .orderedSame { return pathOrder == .orderedAscending }
                let leftLine = left.startLine ?? Int.max
                let rightLine = right.startLine ?? Int.max
                if leftLine != rightLine { return leftLine < rightLine }
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
        } else {
            orderedRootIDs = rootIDs
        }

        for (index, rootID) in orderedRootIDs.enumerated() {
            guard let rootSymbol = symbolsByID[rootID], rootSymbol.kind != .topLevel else { continue }
            if budget <= 0 {
                treeTruncated = true
                break
            }
            budget -= 1
            let pathID = "r\(index)"
            rootIDsOut.append(pathID)
            _ = build(
                symbolID: rootID,
                pathID: pathID,
                parentID: nil,
                depth: 0,
                ancestors: []
            )
        }

        let nodes = preorderIDs.compactMap { nodesByID[$0] }
        return MergeReferenceTree(
            nodes: nodes,
            rootIDs: rootIDsOut,
            modifiedRootCount: rootIDs.count,
            maxDepth: maxDepthSeen,
            isTruncated: treeTruncated || isTruncated
        )
    }

    // MARK: - File topology

    private func buildFileTopology(
        modifiedFiles: [FileDiff],
        rootIDs: [String],
        symbolsByID: [String: MergeReferenceSymbol],
        sourceRevision: String
    ) async throws -> MergeFileReferenceTopology {
        var orderedPaths: [String] = []
        var seenPaths = Set<String>()
        for file in modifiedFiles {
            let path = Self.primaryPath(file)
            guard !path.isEmpty, seenPaths.insert(path).inserted else { continue }
            orderedPaths.append(path)
        }
        guard !orderedPaths.isEmpty else {
            return MergeFileReferenceTopology(nodes: [], edges: [], omittedFileCount: 0, isTruncated: false)
        }

        let pathIndexByPath = Dictionary(
            uniqueKeysWithValues: orderedPaths.enumerated().map { ($0.element, $0.offset) }
        )
        var parsedByPath: [String: SourceReferenceParser.ParsedFile] = [:]
        var topologyParsedBytes = 0
        for file in modifiedFiles {
            try Task.checkCancellation()
            guard Self.isTextFile(file), !file.isDeletedFile else { continue }
            let path = Self.primaryPath(file)
            guard SourceReferenceParser.isAnalyzableFile(path: path) else { continue }
            guard let parsed = try await loadParsedFile(path: path, revision: sourceRevision) else { continue }
            let parsedBytes = Self.estimatedBufferBytes(lines: parsed.sanitizedLines, declarationCount: parsed.declarations.count)
            if topologyParsedBytes + parsedBytes > Self.maxParsedCacheBytes {
                isTruncated = true
                break
            }
            topologyParsedBytes += parsedBytes
            parsedByPath[path] = parsed
        }

        let modifiedSymbolCounts = Dictionary(grouping: rootIDs.compactMap { id -> String? in
            guard let symbol = symbolsByID[id], symbol.kind != .file, symbol.kind != .topLevel else {
                return nil
            }
            return symbol.filePath
        }, by: { $0 }).mapValues(\.count)

        // Modifying file B referencing a symbol declared by modifying file A
        // yields edge A → B. Scan only analyzed modified files and aggregate
        // integer file indices to avoid repeated String hashing in hot loops.
        var edgeCounts: [FileEdgeIndex: Int] = [:]
        if parsedByPath.count > 1 {
            let sortedParsedPaths = parsedByPath.keys.sorted()

            // Build local declaration names (for same-file shadowing) and the
            // inverted declaration index once per file.
            var localDeclarationNamesByPath: [String: Set<String>] = [:]
            localDeclarationNamesByPath.reserveCapacity(parsedByPath.count)
            var declaringIndicesByName: [String: [Int]] = [:]
            for path in sortedParsedPaths {
                guard let parsed = parsedByPath[path],
                      let index = pathIndexByPath[path] else { continue }
                let localNames = parsed.declarationNames
                localDeclarationNamesByPath[path] = localNames
                for name in localNames {
                    var indices = declaringIndicesByName[name] ?? []
                    if indices.count >= Self.maxDeclaringFilesPerName {
                        // Deterministic cap keeps pathological common names bounded.
                        isTruncated = true
                        continue
                    }
                    indices.append(index)
                    declaringIndicesByName[name] = indices
                }
            }

            var topologyWork = 0
            if !declaringIndicesByName.isEmpty {
                scan: for callerPath in sortedParsedPaths {
                    try Task.checkCancellation()
                    guard let parsed = parsedByPath[callerPath],
                          let callerIndex = pathIndexByPath[callerPath] else { continue }
                    let localNames = localDeclarationNamesByPath[callerPath] ?? []
                    for (lineIndex, line) in parsed.sanitizedLines.enumerated() {
                        if lineIndex % 512 == 0 { try Task.checkCancellation() }
                        if SourceReferenceParser.isImportOrPackageLine(line) {
                            continue
                        }
                        let tokenCounts = SourceReferenceParser.identifierCounts(in: line)
                        guard !tokenCounts.isEmpty else { continue }
                        for (token, occurrences) in tokenCounts {
                            // A same-file declaration owns unqualified references in
                            // that file; don't also link another file's same-named
                            // declaration or count recursive/definition tokens.
                            guard !localNames.contains(token),
                                  let declaringIndices = declaringIndicesByName[token] else { continue }
                            for declaringIndex in declaringIndices where declaringIndex != callerIndex {
                                topologyWork += 1
                                if topologyWork > Self.maxTopologyScanOperations {
                                    isTruncated = true
                                    break scan
                                }
                                if topologyWork % 256 == 0 {
                                    try Task.checkCancellation()
                                }
                                let key = FileEdgeIndex(from: declaringIndex, to: callerIndex)
                                let current = edgeCounts[key] ?? 0
                                if current < 10_000 {
                                    let next = min(10_000, current + occurrences)
                                    edgeCounts[key] = next
                                    if next == 10_000 {
                                        isTruncated = true
                                    }
                                } else {
                                    isTruncated = true
                                }
                            }
                        }
                    }
                }
            }
        }

        var selectedPaths = orderedPaths
        var omitted = 0
        if selectedPaths.count > Self.maxFileTopologyNodes {
            var edgeDegree = [Int](repeating: 0, count: orderedPaths.count)
            for key in edgeCounts.keys {
                if key.from < edgeDegree.count { edgeDegree[key.from] += 1 }
                if key.to < edgeDegree.count { edgeDegree[key.to] += 1 }
            }
            let ranked = selectedPaths.sorted { lhs, rhs in
                let lhsCode = parsedByPath[lhs] != nil
                let rhsCode = parsedByPath[rhs] != nil
                if lhsCode != rhsCode { return lhsCode }
                let lhsDegree = pathIndexByPath[lhs].map { edgeDegree[$0] } ?? 0
                let rhsDegree = pathIndexByPath[rhs].map { edgeDegree[$0] } ?? 0
                if lhsDegree != rhsDegree { return lhsDegree > rhsDegree }
                return lhs.localizedStandardCompare(rhs) == .orderedAscending
            }
            selectedPaths = Array(ranked.prefix(Self.maxFileTopologyNodes))
            omitted = orderedPaths.count - selectedPaths.count
            isTruncated = true
        }
        let selectedIndices = Set(selectedPaths.compactMap { pathIndexByPath[$0] })
        var edges: [MergeFileReferenceEdge] = edgeCounts.compactMap { key, count in
            guard selectedIndices.contains(key.from), selectedIndices.contains(key.to),
                  key.from < orderedPaths.count, key.to < orderedPaths.count else { return nil }
            return MergeFileReferenceEdge(
                fromFile: orderedPaths[key.from],
                toFile: orderedPaths[key.to],
                referenceCount: count
            )
        }
        if edges.count > Self.maxFileTopologyEdges {
            edges = Array(edges.sorted {
                if $0.referenceCount != $1.referenceCount { return $0.referenceCount > $1.referenceCount }
                if $0.fromFile != $1.fromFile { return $0.fromFile < $1.fromFile }
                return $0.toFile < $1.toFile
            }.prefix(Self.maxFileTopologyEdges))
            isTruncated = true
        }
        edges.sort {
            if $0.fromFile != $1.fromFile { return $0.fromFile < $1.fromFile }
            return $0.toFile < $1.toFile
        }

        // Collapse strongly connected components before computing longest
        // layers. Cycle members share one layer and downstream files continue
        // from the cycle instead of all collapsing onto layer 0.
        let layers = Self.layeredFilePaths(paths: selectedPaths, edges: edges)
        var adjacency: [String: [String]] = [:]
        for edge in edges {
            adjacency[edge.fromFile, default: []].append(edge.toFile)
        }

        let nodes = selectedPaths.map { path -> MergeFileReferenceNode in
            let reachable = Self.reachableFiles(
                from: path,
                adjacency: adjacency,
                limit: selectedPaths.count
            )
            return MergeFileReferenceNode(
                id: path,
                filePath: path,
                modifiedSymbolCount: modifiedSymbolCounts[path] ?? 0,
                descendantFileCount: reachable.count,
                layer: layers[path] ?? 0,
                isCodeFile: parsedByPath[path] != nil
            )
        }.sorted { lhs, rhs in
            if lhs.layer != rhs.layer { return lhs.layer < rhs.layer }
            return lhs.filePath.localizedStandardCompare(rhs.filePath) == .orderedAscending
        }

        return MergeFileReferenceTopology(
            nodes: nodes,
            edges: edges,
            omittedFileCount: omitted,
            isTruncated: isTruncated
        )
    }

    /// Assigns file topology layers using Tarjan SCC condensation so cycles are
    /// deterministic and files downstream of a cycle keep increasing layers.
    private static func layeredFilePaths(
        paths: [String],
        edges: [MergeFileReferenceEdge]
    ) -> [String: Int] {
        let pathSet = Set(paths)
        var adjacency: [String: [String]] = [:]
        for edge in edges where pathSet.contains(edge.fromFile) && pathSet.contains(edge.toFile) {
            adjacency[edge.fromFile, default: []].append(edge.toFile)
        }
        for key in adjacency.keys {
            adjacency[key]?.sort()
        }

        var nextIndex = 0
        var indices: [String: Int] = [:]
        var lowlinks: [String: Int] = [:]
        var stack: [String] = []
        var onStack = Set<String>()
        var componentByPath: [String: Int] = [:]
        var componentCount = 0

        func strongConnect(_ node: String) {
            indices[node] = nextIndex
            lowlinks[node] = nextIndex
            nextIndex += 1
            stack.append(node)
            onStack.insert(node)
            for next in adjacency[node] ?? [] {
                if indices[next] == nil {
                    strongConnect(next)
                    lowlinks[node] = min(lowlinks[node] ?? 0, lowlinks[next] ?? 0)
                } else if onStack.contains(next) {
                    lowlinks[node] = min(lowlinks[node] ?? 0, indices[next] ?? 0)
                }
            }
            if lowlinks[node] == indices[node] {
                while let member = stack.popLast() {
                    onStack.remove(member)
                    componentByPath[member] = componentCount
                    if member == node { break }
                }
                componentCount += 1
            }
        }

        for path in paths.sorted() where indices[path] == nil {
            strongConnect(path)
        }

        var componentAdjacency: [Int: Set<Int>] = [:]
        var components = Set<Int>()
        for path in paths {
            if let component = componentByPath[path] { components.insert(component) }
        }
        for edge in edges {
            guard let from = componentByPath[edge.fromFile],
                  let to = componentByPath[edge.toFile], from != to else { continue }
            componentAdjacency[from, default: []].insert(to)
        }
        var indegree: [Int: Int] = [:]
        for component in components { indegree[component] = indegree[component] ?? 0 }
        for (_, targets) in componentAdjacency {
            for target in targets { indegree[target, default: 0] += 1 }
        }
        var layerByComponent: [Int: Int] = [:]
        var queue = components.filter { (indegree[$0] ?? 0) == 0 }.sorted()
        var head = 0
        while head < queue.count {
            let component = queue[head]
            head += 1
            for target in (componentAdjacency[component] ?? []).sorted() {
                layerByComponent[target] = max(
                    layerByComponent[target] ?? 0,
                    (layerByComponent[component] ?? 0) + 1
                )
                indegree[target, default: 0] -= 1
                if indegree[target] == 0 {
                    queue.append(target)
                }
            }
        }
        var result: [String: Int] = [:]
        for path in paths {
            let component = componentByPath[path] ?? -1
            result[path] = layerByComponent[component] ?? 0
        }
        return result
    }

    private static func reachableFiles(
        from start: String,
        adjacency: [String: [String]],
        limit: Int
    ) -> Set<String> {
        var visited = Set<String>()
        var stack = adjacency[start] ?? []
        while let current = stack.popLast() {
            guard current != start, visited.insert(current).inserted else { continue }
            if visited.count >= limit { break }
            for next in adjacency[current] ?? [] where !visited.contains(next) {
                stack.append(next)
            }
        }
        return visited
    }

    // MARK: - Git reads and grep

    private func grepReferences(names: [String], revision: String) async throws -> [GrepMatch] {
        guard !names.isEmpty else { return [] }
        var arguments = ["-c", "core.quotePath=false", "grep", "-n", "-F", "-w", "--no-color", "-I"]
        for name in names {
            guard !name.isEmpty, !name.contains("\n"), !name.contains("\u{0}") else { continue }
            arguments.append("-e")
            arguments.append(name)
        }
        arguments.append(revision)
        let result = try await repository.run(
            arguments,
            options: GitRunOptions(
                timeout: 45,
                maxOutputBytes: Self.maxGrepOutputBytes,
                outputLimitPolicy: .truncate
            )
        )
        if result.truncated {
            isTruncated = true
            stopTraversal = true
        }
        if result.exitCode == 1 { return [] }
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: result.stderrString
            )
        }
        let output = result.stdoutString
        let prefix = revision + ":"
        var matches: [GrepMatch] = []
        matches.reserveCapacity(min(output.count / 48, 2_000))
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: true) {
            try Task.checkCancellation()
            let line = String(rawLine)
            guard line.hasPrefix(prefix) else { continue }
            let rest = String(line.dropFirst(prefix.count))
            guard let match = Self.parseGrepPathAndLine(rest) else { continue }
            matches.append(match)
        }
        return matches
    }

    private static let grepLocationRegex = try? NSRegularExpression(
        pattern: "^(.*?):([0-9]+):",
        options: []
    )

    private static func parseGrepPathAndLine(_ text: String) -> GrepMatch? {
        guard let regex = grepLocationRegex else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              match.numberOfRanges >= 3,
              let pathRange = Range(match.range(at: 1), in: text),
              let lineRange = Range(match.range(at: 2), in: text),
              let lineNumber = Int(text[lineRange]), lineNumber > 0 else {
            return nil
        }
        let path = String(text[pathRange])
        guard !path.isEmpty else { return nil }
        return GrepMatch(path: path, line: lineNumber)
    }

    private func loadText(path: String, revision: String) async throws -> String? {
        guard path.contains("\n") == false, path.contains("\u{0}") == false else { return nil }
        let result: GitProcessResult
        do {
            result = try await repository.run(
                ["show", "\(revision):\(path)"],
                options: GitRunOptions(
                    timeout: 20,
                    maxOutputBytes: Self.maxFileBytes,
                    outputLimitPolicy: .truncate
                )
            )
        } catch {
            if Task.isCancelled || error is CancellationError {
                throw CancellationError()
            }
            throw error
        }
        if result.truncated {
            // Treat an over-limit file as unavailable for reference analysis.
            // This is a per-file condition and must not abort the remaining
            // traversal (stopTraversal stays false).
            isTruncated = true
            return nil
        }
        guard result.exitCode == 0, !result.stderrString.contains("does not exist") else {
            return nil
        }
        let data = result.stdout
        if data.prefix(8 * 1024).contains(0) {
            return nil
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }

    private func loadParsedFile(
        path: String,
        revision: String
    ) async throws -> SourceReferenceParser.ParsedFile? {
        let key = "\(revision)|\(path)"
        if let cached = parsedCache[key] { return cached }
        if missingParsed.contains(key) { return nil }
        guard let text = try await loadText(path: path, revision: revision) else {
            missingParsed.insert(key)
            return nil
        }
        let parsed = SourceReferenceParser.parseFile(text: text, path: path)
        let cost = text.utf8.count
            + Self.estimatedBufferBytes(
                lines: parsed.sanitizedLines,
                declarationCount: parsed.declarations.count
            )
            + parsed.declarations.count * 64
        if parsedCacheBytes + cost <= Self.maxParsedCacheBytes {
            parsedCache[key] = parsed
            parsedCacheBytes += cost
        } else {
            isTruncated = true
            stopTraversal = true
        }
        return parsed
    }

    private static func estimatedBufferBytes(
        lines: [String],
        declarationCount: Int
    ) -> Int {
        var total = declarationCount * 48
        for line in lines {
            total += line.utf8.count + 20
        }
        return total
    }

    /// Narrows same-named callee candidates before creating an edge. Without a
    /// full semantic index, prefer callees in the caller's own file and avoid
    /// linking a same-named method's recursive call to another file's overload.
    /// When the caller's file declares that name locally, never fall back to a
    /// same-named declaration in another file (even if the local declaration is
    /// unchanged and therefore absent from the discovered symbol table).
    private static func resolvedCalleeIDs(
        _ calleeIDs: [String],
        token: String,
        callerPath: String,
        callerDeclaresName: Bool,
        enclosing: SourceReferenceParser.Declaration?,
        symbolsByID: [String: MergeReferenceSymbol]
    ) -> [String] {
        if callerDeclaresName {
            return calleeIDs.filter { symbolsByID[$0]?.filePath == callerPath }
        }
        if let enclosing, enclosing.name == token {
            return calleeIDs.filter { symbolsByID[$0]?.filePath == callerPath }
        }
        guard calleeIDs.count > 1 else { return calleeIDs }
        let sameFile = calleeIDs.filter { symbolsByID[$0]?.filePath == callerPath }
        return sameFile.isEmpty ? calleeIDs : sameFile
    }

    private static func reachableCallerCount(
        from start: String,
        callersByCallee: [String: [String]],
        limit: Int
    ) -> Int {
        var visited = Set<String>()
        var stack = callersByCallee[start] ?? []
        while let current = stack.popLast() {
            guard current != start, visited.insert(current).inserted else { continue }
            if visited.count >= limit { break }
            for next in callersByCallee[current] ?? [] where !visited.contains(next) {
                stack.append(next)
            }
        }
        return visited.count
    }

    // MARK: - Helpers

    private static func isTextFile(_ file: FileDiff) -> Bool {
        file.kind == .text || file.kind == .untracked
    }

    private static func primaryPath(_ file: FileDiff) -> String {
        file.newPath.isEmpty ? file.oldPath : file.newPath
    }

    private static func isSearchable(_ kind: MergeReferenceSymbol.Kind?) -> Bool {
        guard let kind else { return false }
        return kind == .method || kind == .type
    }

    private static func symbolID(
        filePath: String,
        kind: MergeReferenceSymbol.Kind,
        name: String,
        startLine: Int
    ) -> String {
        "\(filePath)#\(kind.rawValue)#\(name)#\(startLine)"
    }
}
