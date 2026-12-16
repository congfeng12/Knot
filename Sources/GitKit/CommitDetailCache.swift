import Foundation

/// Per-repository bounded cache for immutable commit-level details.
actor CommitDetailCache {
    private var statistics: [String: CommitStatistics] = [:]
    private var access: [String: UInt64] = [:]
    private var counter: UInt64 = 0
    private let limit = 64

    func cachedStatistics(oid: String) -> CommitStatistics? {
        guard let value = statistics[oid] else { return nil }
        counter &+= 1
        access[oid] = counter
        return value
    }

    func storeStatistics(_ value: CommitStatistics, oid: String) {
        counter &+= 1
        statistics[oid] = value
        access[oid] = counter
        if statistics.count > limit {
            let overflow = statistics.count - limit
            let oldest = access.sorted { $0.value < $1.value }.prefix(overflow).map(\.key)
            for key in oldest {
                statistics.removeValue(forKey: key)
                access.removeValue(forKey: key)
            }
        }
    }
}
