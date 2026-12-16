import Foundation

/// Bounded, repo-scoped cache for immutable OID-based BranchDetails probes.
actor BranchDetailsCache {
    static let shared = BranchDetailsCache()

    private var mergeBases: [String: String] = [:]
    private var revLists: [String: Int] = [:]
    private var ancestors: [String: Bool] = [:]
    private var nameStatus: [String: NameStatusDetails] = [:]
    private var lineStats: [String: LineChangeStatistics] = [:]
    private var subjects: [String: String] = [:]
    private var authors: [String: BranchAuthor] = [:]
    private let limit = 512

    private func key(_ parts: [String]) -> String {
        parts.joined(separator: "\u{0}")
    }

    func mergeBase(repo: String, a: String, b: String) -> String? {
        let pair = a <= b ? [a, b] : [b, a]
        return mergeBases[key([repo, "mb"] + pair)]
    }

    func storeMergeBase(repo: String, a: String, b: String, value: String) {
        let pair = a <= b ? [a, b] : [b, a]
        mergeBases[key([repo, "mb"] + pair)] = value
        trim(&mergeBases)
    }

    func revListCount(repo: String, from base: String, to tip: String) -> Int? {
        revLists[key([repo, "rl", base, tip])]
    }

    func storeRevListCount(repo: String, from base: String, to tip: String, value: Int) {
        revLists[key([repo, "rl", base, tip])] = value
        trim(&revLists)
    }

    func isAncestor(repo: String, ancestor: String, descendant: String) -> Bool? {
        ancestors[key([repo, "anc", ancestor, descendant])]
    }

    func storeIsAncestor(repo: String, ancestor: String, descendant: String, value: Bool) {
        ancestors[key([repo, "anc", ancestor, descendant])] = value
        trim(&ancestors)
    }

    func nameStatusDetails(repo: String, base: String, tip: String) -> NameStatusDetails? {
        nameStatus[key([repo, "ns", base, tip])]
    }

    func storeNameStatusDetails(repo: String, base: String, tip: String, value: NameStatusDetails) {
        nameStatus[key([repo, "ns", base, tip])] = value
        trim(&nameStatus)
    }

    func lineChangeStatistics(repo: String, base: String, tip: String) -> LineChangeStatistics? {
        lineStats[key([repo, "ls", base, tip])]
    }

    func storeLineChangeStatistics(repo: String, base: String, tip: String, value: LineChangeStatistics) {
        lineStats[key([repo, "ls", base, tip])] = value
        trim(&lineStats)
    }

    func commitSubject(oid: String) -> String? {
        subjects[oid]
    }

    func storeCommitSubject(oid: String, value: String?) {
        guard let value else { return }
        subjects[oid] = value
        trim(&subjects)
    }

    func commitAuthor(oid: String) -> BranchAuthor? {
        authors[oid]
    }

    func storeCommitAuthor(oid: String, value: BranchAuthor?) {
        guard let value else { return }
        authors[oid] = value
        trim(&authors)
    }

    private func trim<Value>(_ dictionary: inout [String: Value]) {
        if dictionary.count > limit {
            let overflow = dictionary.count - limit
            for key in dictionary.keys.prefix(overflow) {
                dictionary.removeValue(forKey: key)
            }
        }
    }
}
