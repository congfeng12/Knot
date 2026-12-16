import Foundation

enum CommitOriginCacheLookup: Sendable {
    case miss
    case hit(String?)
}

/// Per-repository bounded cache for immutable commit-level details.
actor CommitDetailCache {
    private var statistics: [String: CommitStatistics] = [:]
    private var access: [String: UInt64] = [:]
    private var counter: UInt64 = 0
    private let limit = 64

    private struct OriginEntry {
        let branch: String?
        let expiresAt: Date
    }

    private var origins: [String: OriginEntry] = [:]
    private let originTTL: TimeInterval = 30
    private let originLimit = 128

    func cachedOrigin(oid: String) -> CommitOriginCacheLookup {
        guard let entry = origins[oid] else { return .miss }
        guard entry.expiresAt > Date() else {
            origins.removeValue(forKey: oid)
            return .miss
        }
        return .hit(entry.branch)
    }

    func storeOrigin(branch: String?, oid: String) {
        if origins.count >= originLimit, origins[oid] == nil {
            origins.removeAll(keepingCapacity: true)
        }
        origins[oid] = OriginEntry(
            branch: branch,
            expiresAt: Date().addingTimeInterval(originTTL)
        )
    }

    func invalidateOrigins() {
        origins.removeAll()
    }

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
