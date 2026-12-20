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
    static let maxGrepNamesPerCall = 18
    static let maxGrepOutputBytes = 4_000_000
    static let maxFileBytes = 1_500_000
    static let maxGrepMatchesPerScan = 18_000

    private let repository: GitRepository
    private var textCache: [String: String] = [:]
    private var missingText: Set<String> = []
    private var parsedCache: [String: SourceReferenceParser.ParsedFile] = [:]
    private var missingParsed: Set<String> = []
    private var isTruncated = false

    init(repository: GitRepository) {
        self.repository = repository
    }

    struct FileEdgeKey: Hashable {
        let from: String
        let to: String
    }

    struct GrepMatch: Hashable {
        let path: String
        let line: Int
    }

    func analyze(
        review: MergeReviewDiff,
        maxDepth: Int = 16
    ) async throws -> MergeReferenceAnalysis {
        textCache.removeAll()
        missingText.removeAll()
        parsedCache.removeAll()
        missingParsed.removeAll()
        isTruncated = false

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
            let canonical = "\(filePath)|\(declaration.kind.rawValue)|\(name)"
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
            if symbolsByID[id] == nil {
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
            }
            rootIDByCanonical[canonical] = id
        }

        // MARK: Modified declaration extraction
        for file in modifiedFiles {
            try Task.checkCancellation()
            let sourcePath = Self.primaryPath(file)
            let oldPath = file.oldPath.isEmpty ? sourcePath : file.oldPath

            guard file.kind == .text, SourceReferenceParser.isAnalyzableFile(path: sourcePath) else {
                addFileRootSymbol(filePath: sourcePath)
                continue
            }

            let sourceParsed: SourceReferenceParser.ParsedFile?
            if file.isDeletedFile {
                sourceParsed = nil
            } else {
                sourceParsed = await loadParsedFile(path: sourcePath, revision: sourceRevision)
            }

            var oldParsed: SourceReferenceParser.ParsedFile?
            if !file.isNewFile {
                oldParsed = await loadParsedFile(path: oldPath, revision: baseRevision)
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
            let newDeclarations = sourceParsed?.declarations ?? []
            for line in newLineNumbers {
                if let declaration = SourceReferenceParser.enclosingDeclaration(
                    line: line,
                    declarations: newDeclarations
                ) {
                    addRootSymbol(filePath: sourcePath, declaration: declaration)
                    mappedAny = true
                } else {
                    unmappedChange = true
                }
            }
            let oldDeclarations = oldParsed?.declarations ?? []
            for line in oldLineNumbers {
                if let declaration = SourceReferenceParser.enclosingDeclaration(
                    line: line,
                    declarations: oldDeclarations
                ) {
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
        while !frontier.isEmpty, currentDepth < depthLimit, !isTruncated {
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
                        break
                    }
                    matchBudget -= 1
                    guard SourceReferenceParser.isAnalyzableFile(path: match.path) else { continue }
                    guard let parsed = await loadParsedFile(path: match.path, revision: sourceRevision) else {
                        continue
                    }
                    guard match.line >= 1, match.line <= parsed.sanitizedLines.count else { continue }
                    let sanitizedLine = parsed.sanitizedLines[match.line - 1]
                    let tokens = SourceReferenceParser.identifiers(in: sanitizedLine)
                    guard !tokens.isEmpty else { continue }
                    let matchedNames = tokens.filter { namesToSymbols[$0] != nil }
                    guard !matchedNames.isEmpty else { continue }
                    let enclosing = SourceReferenceParser.enclosingDeclaration(
                        line: match.line,
                        declarations: parsed.declarations
                    )
                    for token in matchedNames.sorted() {
                        guard let calleeIDs = namesToSymbols[token] else { continue }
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
                        if isTruncated { break }
                    }
                    if isTruncated { break }
                }
                if isTruncated { break }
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
        let topology = await buildFileTopology(
            modifiedFiles: modifiedFiles,
            rootIDs: rootIDs,
            symbolsByID: symbolsByID,
            sourceRevision: sourceRevision
        )

        return MergeReferenceAnalysis(
            tree: tree,
            fileTopology: topology,
            modifiedFileCount: review.files.count,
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
    ) async -> MergeFileReferenceTopology {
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

        var parsedByPath: [String: SourceReferenceParser.ParsedFile] = [:]
        var declarationStartLines: [String: [Int: SourceReferenceParser.Declaration]] = [:]
        for file in modifiedFiles {
            guard file.kind == .text, !file.isDeletedFile else { continue }
            let path = Self.primaryPath(file)
            guard SourceReferenceParser.isAnalyzableFile(path: path) else { continue }
            guard let parsed = await loadParsedFile(path: path, revision: sourceRevision) else { continue }
            parsedByPath[path] = parsed
            var starts: [Int: SourceReferenceParser.Declaration] = [:]
            for declaration in parsed.declarations where declaration.kind == .method {
                if starts[declaration.startLine] == nil {
                    starts[declaration.startLine] = declaration
                }
            }
            declarationStartLines[path] = starts
        }

        let modifiedSymbolCounts = Dictionary(grouping: rootIDs.compactMap { id -> String? in
            guard let symbol = symbolsByID[id], symbol.kind != .file, symbol.kind != .topLevel else {
                return nil
            }
            return symbol.filePath
        }, by: { $0 }).mapValues(\.count)

        // Modifying file B calling a symbol declared by modifying file A yields
        // edge A → B. Scan only analyzed modified files to keep it bounded.
        let declaredFilesByName = Self.declaredFilesByName(in: parsedByPath)
        var edgeCounts: [FileEdgeKey: Int] = [:]
        for (callerPath, parsed) in parsedByPath.sorted(by: { $0.key < $1.key }) {
            try? Task.checkCancellation()
            let starts = declarationStartLines[callerPath] ?? [:]
            for (lineIndex, line) in parsed.sanitizedLines.enumerated() {
                let tokens = SourceReferenceParser.identifiers(in: line)
                guard !tokens.isEmpty else { continue }
                let lineNumber = lineIndex + 1
                for token in tokens {
                    guard let declaringFiles = declaredFilesByName[token] else { continue }
                    if let localDeclaration = starts[lineNumber],
                       localDeclaration.kind == .method,
                       localDeclaration.name == token,
                       declaringFiles.contains(callerPath) {
                        // A same-named method definition in this file is not a
                        // reference to another file's method.
                        continue
                    }
                    for declaringPath in declaringFiles where declaringPath != callerPath {
                        let key = FileEdgeKey(from: declaringPath, to: callerPath)
                        let current = edgeCounts[key] ?? 0
                        if current < 10_000 {
                            edgeCounts[key] = current + 1
                        }
                    }
                }
            }
        }

        var selectedPaths = orderedPaths
        var omitted = 0
        if selectedPaths.count > Self.maxFileTopologyNodes {
            let edgeDegree: [String: Int] = Dictionary(grouping: edgeCounts.keys.flatMap { [$0.from, $0.to] }, by: { $0 })
                .mapValues(\.count)
            let ranked = selectedPaths.sorted { lhs, rhs in
                let lhsCode = parsedByPath[lhs] != nil
                let rhsCode = parsedByPath[rhs] != nil
                if lhsCode != rhsCode { return lhsCode }
                let lhsDegree = edgeDegree[lhs] ?? 0
                let rhsDegree = edgeDegree[rhs] ?? 0
                if lhsDegree != rhsDegree { return lhsDegree > rhsDegree }
                return lhs.localizedStandardCompare(rhs) == .orderedAscending
            }
            selectedPaths = Array(ranked.prefix(Self.maxFileTopologyNodes))
            omitted = orderedPaths.count - selectedPaths.count
            isTruncated = true
        }
        let selectedSet = Set(selectedPaths)
        var edges: [MergeFileReferenceEdge] = edgeCounts.compactMap { key, count in
            guard selectedSet.contains(key.from), selectedSet.contains(key.to) else { return nil }
            return MergeFileReferenceEdge(fromFile: key.from, toFile: key.to, referenceCount: count)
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

        // Assign layers by longest directed path from files with no incoming
        // references, keeping cycles deterministic.
        var adjacency: [String: [String]] = [:]
        var indegree: [String: Int] = [:]
        for path in selectedPaths { indegree[path] = 0 }
        for edge in edges {
            adjacency[edge.fromFile, default: []].append(edge.toFile)
            indegree[edge.toFile, default: 0] += 1
        }
        var layers = Dictionary(uniqueKeysWithValues: selectedPaths.map { ($0, 0) })
        var queue = selectedPaths.filter { (indegree[$0] ?? 0) == 0 }.sorted()
        var head = 0
        var processed = Set<String>()
        while head < queue.count {
            let from = queue[head]
            head += 1
            processed.insert(from)
            for to in (adjacency[from] ?? []).sorted() {
                layers[to] = max(layers[to] ?? 0, (layers[from] ?? 0) + 1)
                indegree[to, default: 0] -= 1
                if indegree[to] == 0 {
                    queue.append(to)
                }
            }
        }
        for path in selectedPaths where !processed.contains(path) {
            // Cycle member: keep layer 0 so its outgoing edges remain visible.
            layers[path] = 0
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

    private static func declaredFilesByName(
        in parsedByPath: [String: SourceReferenceParser.ParsedFile]
    ) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for (path, parsed) in parsedByPath {
            for declaration in parsed.declarations {
                guard !declaration.name.isEmpty else { continue }
                result[declaration.name, default: []].insert(path)
            }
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
        var arguments = ["grep", "-n", "-F", "-w", "--no-color", "-I"]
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
        if result.truncated { isTruncated = true }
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

    private func loadText(path: String, revision: String) async -> String? {
        let key = "\(revision)|\(path)"
        if let cached = textCache[key] { return cached }
        if missingText.contains(key) { return nil }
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
            missingText.insert(key)
            return nil
        }
        if result.truncated { isTruncated = true }
        guard result.exitCode == 0, !result.stderrString.contains("does not exist") else {
            missingText.insert(key)
            return nil
        }
        let data = result.stdout
        if data.prefix(8 * 1024).contains(0) {
            missingText.insert(key)
            return nil
        }
        guard let text = String(data: data, encoding: .utf8) else {
            missingText.insert(key)
            return nil
        }
        textCache[key] = text
        return text
    }

    private func loadParsedFile(
        path: String,
        revision: String
    ) async -> SourceReferenceParser.ParsedFile? {
        let key = "\(revision)|\(path)"
        if let cached = parsedCache[key] { return cached }
        if missingParsed.contains(key) { return nil }
        guard let text = await loadText(path: path, revision: revision) else {
            missingParsed.insert(key)
            return nil
        }
        let parsed = SourceReferenceParser.parseFile(text: text, path: path)
        parsedCache[key] = parsed
        return parsed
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
