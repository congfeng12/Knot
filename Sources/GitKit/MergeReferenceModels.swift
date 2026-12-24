import Foundation

/// A source declaration touched by the merge review diff or discovered as a
/// caller/referencer of a modified declaration.
public struct MergeReferenceSymbol: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case method
        case type
        case file
        case topLevel

        /// Relative priority when two declarations cover the same line.
        var specificity: Int {
            switch self {
            case .method: return 3
            case .type: return 2
            case .topLevel: return 1
            case .file: return 0
            }
        }
    }

    public let id: String
    public let filePath: String
    public let name: String
    public let kind: Kind
    public let startLine: Int?
    public let endLine: Int?
    public let isModified: Bool
    public let isInModifiedFile: Bool

    public init(
        id: String,
        filePath: String,
        name: String,
        kind: Kind,
        startLine: Int?,
        endLine: Int?,
        isModified: Bool,
        isInModifiedFile: Bool
    ) {
        self.id = id
        self.filePath = filePath
        self.name = name
        self.kind = kind
        self.startLine = startLine
        self.endLine = endLine
        self.isModified = isModified
        self.isInModifiedFile = isInModifiedFile
    }

    public var fileName: String {
        (filePath as NSString).lastPathComponent
    }

    public var lineLabel: String? {
        guard let startLine else { return nil }
        if let endLine, endLine > startLine {
            return "\(startLine)-\(endLine)"
        }
        return "\(startLine)"
    }
}

/// One node in the flattened multi-column reference tree. `depth` is the
/// incoming reference depth (0 = modified root declaration, 1 = direct
/// referencer, …), and `childrenIDs` point at nodes at `depth + 1`.
public struct MergeReferenceTreeNode: Identifiable, Sendable, Equatable {
    public let id: String
    public let symbol: MergeReferenceSymbol
    public let parentID: String?
    public let depth: Int
    public let childrenIDs: [String]
    public let directChildCount: Int
    /// Unique descendant files reachable below this node, excluding the
    /// node's own file path. Shown as “下级文件 N” on every card.
    public let descendantFileCount: Int
    public let descendantNodeCount: Int

    public init(
        id: String,
        symbol: MergeReferenceSymbol,
        parentID: String?,
        depth: Int,
        childrenIDs: [String],
        directChildCount: Int,
        descendantFileCount: Int,
        descendantNodeCount: Int
    ) {
        self.id = id
        self.symbol = symbol
        self.parentID = parentID
        self.depth = depth
        self.childrenIDs = childrenIDs
        self.directChildCount = directChildCount
        self.descendantFileCount = descendantFileCount
        self.descendantNodeCount = descendantNodeCount
    }
}

public struct MergeReferenceTree: Sendable, Equatable {
    public let nodes: [MergeReferenceTreeNode]
    public let rootIDs: [String]
    public let modifiedRootCount: Int
    /// Highest depth present in `nodes`; the analyzer supports at least 10
    /// reference levels by default.
    public let maxDepth: Int
    public let isTruncated: Bool

    public init(
        nodes: [MergeReferenceTreeNode],
        rootIDs: [String],
        modifiedRootCount: Int,
        maxDepth: Int,
        isTruncated: Bool
    ) {
        self.nodes = nodes
        self.rootIDs = rootIDs
        self.modifiedRootCount = modifiedRootCount
        self.maxDepth = maxDepth
        self.isTruncated = isTruncated
    }

    public var isEmpty: Bool { nodes.isEmpty }

    public func node(for id: String) -> MergeReferenceTreeNode? {
        nodes.first { $0.id == id }
    }
}

public struct MergeFileReferenceNode: Identifiable, Hashable, Sendable {
    public let id: String
    public let filePath: String
    public let modifiedSymbolCount: Int
    public let descendantFileCount: Int
    public let layer: Int
    public let isCodeFile: Bool

    public init(
        id: String,
        filePath: String,
        modifiedSymbolCount: Int,
        descendantFileCount: Int,
        layer: Int,
        isCodeFile: Bool
    ) {
        self.id = id
        self.filePath = filePath
        self.modifiedSymbolCount = modifiedSymbolCount
        self.descendantFileCount = descendantFileCount
        self.layer = layer
        self.isCodeFile = isCodeFile
    }

    public var fileName: String {
        (filePath as NSString).lastPathComponent
    }
}

/// Directed file edge: `fromFile` declares a symbol referenced by code in
/// `toFile`, so the arrow guides review from the declaring change to its
/// referencing change. `referenceCount` is the number of reference-token
/// occurrences in `toFile` resolved to declarations in `fromFile`.
public struct MergeFileReferenceEdge: Hashable, Sendable {
    public let fromFile: String
    public let toFile: String
    public let referenceCount: Int

    public init(fromFile: String, toFile: String, referenceCount: Int) {
        self.fromFile = fromFile
        self.toFile = toFile
        self.referenceCount = referenceCount
    }
}

public struct MergeFileReferenceTopology: Sendable, Equatable {
    public let nodes: [MergeFileReferenceNode]
    public let edges: [MergeFileReferenceEdge]
    public let omittedFileCount: Int
    public let isTruncated: Bool

    public init(
        nodes: [MergeFileReferenceNode],
        edges: [MergeFileReferenceEdge],
        omittedFileCount: Int,
        isTruncated: Bool
    ) {
        self.nodes = nodes
        self.edges = edges
        self.omittedFileCount = omittedFileCount
        self.isTruncated = isTruncated
    }

    public var isEmpty: Bool { nodes.isEmpty }
}

public struct MergeReferenceAnalysis: Sendable, Equatable {
    public let tree: MergeReferenceTree
    public let fileTopology: MergeFileReferenceTopology
    public let modifiedFileCount: Int
    public let isTruncated: Bool
    /// All modified root declarations discovered from the diff, retained even
    /// when the rendered reference tree reaches its node budget.
    public let modifiedSymbols: [MergeReferenceSymbol]

    public init(
        tree: MergeReferenceTree,
        fileTopology: MergeFileReferenceTopology,
        modifiedFileCount: Int,
        isTruncated: Bool,
        modifiedSymbols: [MergeReferenceSymbol] = []
    ) {
        self.tree = tree
        self.fileTopology = fileTopology
        self.modifiedFileCount = modifiedFileCount
        self.isTruncated = isTruncated
        self.modifiedSymbols = modifiedSymbols
    }
}
