import Foundation
import GitKit
import RepoKit

/// Snapshot-derived change lists, rebuilt only when status changes.
struct ChangePresentation: Sendable {
    let staged: [StatusEntry]
    let unstaged: [StatusEntry]
    let conflicts: [StatusEntry]

    static let empty = ChangePresentation(staged: [], unstaged: [], conflicts: [])

    init(staged: [StatusEntry], unstaged: [StatusEntry], conflicts: [StatusEntry]) {
        self.staged = staged
        self.unstaged = unstaged
        self.conflicts = conflicts
    }

    init(status: StatusSnapshot) {
        staged = status.staged
        unstaged = status.unstaged
        conflicts = status.conflicts
    }
}

/// Snapshot-derived sidebar maps, rebuilt only when refs/HEAD state changes.
struct SidebarPresentation: Sendable {
    let localBranches: [RefInfo]
    let searchableBranches: [RefInfo]
    let tags: [RefInfo]
    let checkedOutBranchName: String?
    let localBranchNames: Set<String>
    let localOnlyBranchNames: Set<String>
    let remoteLocalNames: [String: String]
    let protectedBranchNames: Set<String>
    let remoteDeletionTargets: [String: [RepoViewModel.RemoteBranchTarget]]

    static let empty = SidebarPresentation()

    init() {
        localBranches = []
        searchableBranches = []
        tags = []
        checkedOutBranchName = nil
        localBranchNames = []
        localOnlyBranchNames = []
        remoteLocalNames = [:]
        protectedBranchNames = []
        remoteDeletionTargets = [:]
    }

    init(snapshot: RepoSnapshot) {
        let branches = snapshot.refs.filter { $0.kind == .branch }
        localBranches = branches
        searchableBranches = snapshot.refs.filter { ref in
            ref.kind == .branch
                || (ref.kind == .remoteBranch && !ref.shortName.hasSuffix("/HEAD"))
        }
        tags = snapshot.refs.filter { $0.kind == .tag }
        let checkedOut = branches.first(where: \.isHead)?.shortName
            ?? snapshot.status.branch.headline
        checkedOutBranchName = checkedOut
        let branchNames = Set(branches.map(\.shortName))
        localBranchNames = branchNames
        var protectedNames = Set(branches.map(\.shortName).filter {
            BranchProtection.isProtectedLocalBranch($0)
        })
        if let checkedOut { protectedNames.insert(checkedOut) }
        protectedBranchNames = protectedNames

        let remoteNames = snapshot.remotes.map(\.name).sorted { $0.count > $1.count }
        var localNamesByRemote: [String: String] = [:]
        var remoteShortNames = Set<String>()
        for ref in snapshot.refs where ref.kind == .remoteBranch {
            remoteShortNames.insert(ref.shortName)
            if let remote = remoteNames.first(where: { ref.shortName.hasPrefix($0 + "/") }) {
                localNamesByRemote[ref.shortName] = String(
                    ref.shortName.dropFirst(remote.count + 1)
                )
            } else if let slash = ref.shortName.firstIndex(of: "/") {
                localNamesByRemote[ref.shortName] = String(
                    ref.shortName[ref.shortName.index(after: slash)...]
                )
            }
        }
        remoteLocalNames = localNamesByRemote
        let remoteBranchLocalNames = Set(localNamesByRemote.values)
        localOnlyBranchNames = Set(branches.filter { branch in
            let hasUpstream = !(branch.upstream ?? "").isEmpty
            return !hasUpstream && !remoteBranchLocalNames.contains(branch.shortName)
        }.map(\.shortName))

        var targetsByBranch: [String: [RepoViewModel.RemoteBranchTarget]] = [:]
        for local in branches {
            var targets: [RepoViewModel.RemoteBranchTarget] = []
            if let upstream = local.upstream, !upstream.isEmpty,
               let remote = snapshot.remotes
                   .map(\.name)
                   .filter({ upstream.hasPrefix($0 + "/") })
                   .max(by: { $0.count < $1.count }) {
                let branch = String(upstream.dropFirst(remote.count + 1))
                if !branch.isEmpty {
                    targets.append(
                        RepoViewModel.RemoteBranchTarget(
                            remoteName: remote,
                            branchName: branch
                        )
                    )
                }
            }
            if targets.isEmpty {
                for remote in snapshot.remotes.map(\.name) {
                    if remoteShortNames.contains("\(remote)/\(local.shortName)") {
                        targets.append(
                            RepoViewModel.RemoteBranchTarget(
                                remoteName: remote,
                                branchName: local.shortName
                            )
                        )
                    }
                }
            }
            if !targets.isEmpty {
                targetsByBranch[local.shortName] = Array(Set(targets)).sorted {
                    $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
                }
            }
        }
        remoteDeletionTargets = targetsByBranch
    }
}

/// Decoration lookup cache for History rows. Rebuilt when refs change.
struct HistoryReferencePresentation: Sendable {
    struct DisplayRef: Hashable, Sendable {
        let name: String
        let isTag: Bool
    }

    let tags: Set<String>
    let remotePrefixes: [String]

    static let empty = HistoryReferencePresentation(tags: [], remotePrefixes: [])

    init(tags: Set<String>, remotePrefixes: [String]) {
        self.tags = tags
        self.remotePrefixes = remotePrefixes
    }

    init(snapshot: RepoSnapshot) {
        tags = Set(snapshot.refs.filter { $0.kind == .tag }.map(\.shortName))
        remotePrefixes = snapshot.remotes.map { $0.name + "/" }
    }

    func displayRefs(for commit: Commit) -> [DisplayRef] {
        var result: [DisplayRef] = []
        for decoration in commit.decorations {
            var name = decoration
            var isTag = false

            if name.hasPrefix("tag: ") {
                name.removeFirst("tag: ".count)
                isTag = true
            }
            if name.hasPrefix("HEAD -> ") {
                name.removeFirst("HEAD -> ".count)
            }
            if name == "HEAD" || name.hasPrefix("HEAD,") { continue }
            for prefix in remotePrefixes where name.hasPrefix(prefix) {
                name.removeFirst(prefix.count)
            }
            if name.hasSuffix(")"), let range = name.range(of: " (") {
                // Decorations such as "origin/main (1 commit behind)".
                name = String(name[..<range.lowerBound])
            }
            guard !name.isEmpty else { continue }
            let ref = DisplayRef(name: name, isTag: isTag || tags.contains(name))
            if !result.contains(ref) { result.append(ref) }
            if result.count == 3 { break }
        }
        return result
    }
}
