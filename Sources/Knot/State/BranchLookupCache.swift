import Foundation
import GitKit
import RepoKit

/// Memoizes sorted branch lists and ref lookups for sheets and the command
/// palette. SwiftUI re-evaluates computed properties on every model publish;
/// rebuilding/sorting every branch there made typing and refreshes expensive
/// on repositories with many refs.
@MainActor
final class BranchLookupCache: ObservableObject {
    private var key = ""
    private(set) var localBranches: [RefInfo] = []
    private(set) var searchableRefs: [RefInfo] = []
    private(set) var startPointRefs: [RefInfo] = []
    private var refsByID: [String: RefInfo] = [:]
    private var refsByName: [String: RefInfo] = [:]

    func prepare(
        snapshot: RepoSnapshot,
        repositoryPath: String,
        includeTags: Bool = false
    ) {
        let nextKey = "\(repositoryPath)|\(snapshot.refsRevision)|\(snapshot.refs.count)|\(includeTags ? "tags" : "sheets")"
        guard nextKey != key else { return }
        key = nextKey

        var locals: [RefInfo] = []
        var remotes: [RefInfo] = []
        var extra: [RefInfo] = []
        var byID: [String: RefInfo] = [:]
        var byName: [String: RefInfo] = [:]

        for ref in snapshot.refs {
            switch ref.kind {
            case .branch:
                locals.append(ref)
                byID[ref.id] = ref
                if byName[ref.shortName] == nil { byName[ref.shortName] = ref }
            case .remoteBranch where !ref.shortName.hasSuffix("/HEAD"):
                remotes.append(ref)
                byID[ref.id] = ref
                if byName[ref.shortName] == nil { byName[ref.shortName] = ref }
            case .tag where includeTags:
                extra.append(ref)
                byID[ref.id] = ref
                if byName[ref.shortName] == nil { byName[ref.shortName] = ref }
            default:
                break
            }
        }

        locals.sort { lhs, rhs in
            if lhs.isHead != rhs.isHead { return lhs.isHead }
            return lhs.shortName.localizedStandardCompare(rhs.shortName) == .orderedAscending
        }
        remotes.sort { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending }
        extra.sort { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending }

        localBranches = locals
        searchableRefs = locals + remotes
        startPointRefs = locals + remotes + extra
        refsByID = byID
        refsByName = byName
    }

    func branch(forID id: String) -> RefInfo? {
        refsByID[id]
    }

    func ref(named name: String) -> RefInfo? {
        refsByName[name]
    }
}

/// Memoizes the rendered folder tree for the sidebar. Only the cheap
/// flatten step (filtering collapsed folders) runs when unrelated model state
/// changes; the build/localized-sort work is reused until refs or search change.
@MainActor
final class BranchTreeMemo: ObservableObject {
    private var treeKey = ""
    private var tree: [BranchTreeNode] = []
    private var rowsKey = ""
    private var rowsResult: [BranchTreeNode] = []
    private var rowsCollapsed: Set<String> = []
    private var rowsForceExpanded = false
    private var folderTreeKey = ""
    private var folderTree: [BranchTreeNode] = []
    private var folderKey = ""
    private var folders: Set<String> = []

    func rows(
        key: String,
        branches: [RefInfo],
        collapsed: Set<String>,
        forceExpanded: Bool
    ) -> [BranchTreeNode] {
        if treeKey != key {
            tree = BranchTreeBuilder.build(from: branches)
            treeKey = key
            rowsKey = ""
        }
        if rowsKey != key || rowsCollapsed != collapsed || rowsForceExpanded != forceExpanded {
            rowsResult = BranchTreeBuilder.flatten(tree, collapsed: forceExpanded ? [] : collapsed)
            rowsKey = key
            rowsCollapsed = collapsed
            rowsForceExpanded = forceExpanded
        }
        return rowsResult
    }

    func folderIDs(key: String, branches: [RefInfo]) -> Set<String> {
        if folderTreeKey != key {
            folderTree = BranchTreeBuilder.build(from: branches)
            folderTreeKey = key
            folderKey = ""
        }
        if folderKey != key {
            folders = BranchTreeBuilder.folderIDs(from: folderTree)
            folderKey = key
        }
        return folders
    }
}

/// Memoizes sidebar branch/tag filtering until refs or the search query
/// change, so unrelated model publishes do not rescan every ref.
@MainActor
final class SidebarFilterMemo: ObservableObject {
    private var branchKey = ""
    private var branchResult: [RefInfo] = []
    private var tagKey = ""
    private var tagResult: [RefInfo] = []

    func filteredBranches(key: String, source: [RefInfo], query: String) -> [RefInfo] {
        if branchKey != key {
            branchResult = query.isEmpty
                ? source
                : source.filter { $0.shortName.localizedCaseInsensitiveContains(query) }
            branchKey = key
        }
        return branchResult
    }

    func filteredTags(key: String, source: [RefInfo], query: String) -> [RefInfo] {
        if tagKey != key {
            tagResult = query.isEmpty
                ? source
                : source.filter { $0.shortName.localizedCaseInsensitiveContains(query) }
            tagKey = key
        }
        return tagResult
    }
}
