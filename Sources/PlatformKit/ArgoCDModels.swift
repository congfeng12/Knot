import Foundation

/// One resource reported by Argo CD (application status or resource tree).
public struct ArgoCDResourceStatus: Sendable, Equatable {
    public let kind: String
    public let name: String
    public let namespace: String?
    public let syncStatus: String?
    public let healthStatus: String?
    public let images: [String]
    public let createdAt: Date?

    public init(
        kind: String,
        name: String,
        namespace: String? = nil,
        syncStatus: String? = nil,
        healthStatus: String? = nil,
        images: [String] = [],
        createdAt: Date? = nil
    ) {
        self.kind = kind
        self.name = name
        self.namespace = namespace
        self.syncStatus = syncStatus
        self.healthStatus = healthStatus
        self.images = images
        self.createdAt = createdAt
    }
}

/// Why an Argo CD deployment is not ready yet.
public enum ArgoCDWaitReason: Sendable, Equatable {
    case operationRunning
    case notSynced(String)
    case notHealthy(String)
    case waitingTarget(String)
    case waitingFreshTarget(String)
    case targetNotHealthy(String)
}

/// Deployment readiness derived from an Argo CD application status snapshot.
public enum ArgoCDDeploymentReadiness: Sendable, Equatable {
    case ready
    case waiting(ArgoCDWaitReason)
    case failed(String)
}

/// Parsed Argo CD application status, optionally enriched with resource-tree
/// nodes (including Pods, whose health tells whether containers started).
public struct ArgoCDApplicationSnapshot: Sendable, Equatable {
    public let name: String
    public let syncStatus: String
    public let healthStatus: String
    public let operationPhase: String?
    public let operationMessage: String?
    public let images: [String]
    public let resources: [ArgoCDResourceStatus]

    public init(
        name: String,
        syncStatus: String,
        healthStatus: String,
        operationPhase: String? = nil,
        operationMessage: String? = nil,
        images: [String] = [],
        resources: [ArgoCDResourceStatus] = []
    ) {
        self.name = name
        self.syncStatus = syncStatus
        self.healthStatus = healthStatus
        self.operationPhase = operationPhase
        self.operationMessage = operationMessage
        self.images = images
        self.resources = resources
    }

    /// Parses `/api/v1/applications/{name}` and optional resource-tree JSON.
    /// Resource-tree nodes take precedence for health because they include
    /// Pods and the live container status after a rollout.
    public static func parse(
        applicationData: Data,
        resourceTreeData: Data? = nil
    ) -> ArgoCDApplicationSnapshot? {
        guard let object = try? JSONSerialization.jsonObject(with: applicationData) as? [String: Any] else {
            return nil
        }
        let metadata = object["metadata"] as? [String: Any]
        let name = string(metadata?["name"]) ?? ""
        let status = object["status"] as? [String: Any] ?? [:]
        let sync = status["sync"] as? [String: Any]
        let health = status["health"] as? [String: Any]
        let operation = status["operationState"] as? [String: Any]
        let summary = status["summary"] as? [String: Any]
        let summaryImages = stringArray(summary?["images"])

        var resources = parseResources(status["resources"])
        if let resourceTreeData,
           let treeObject = try? JSONSerialization.jsonObject(with: resourceTreeData) as? [String: Any],
           let nodes = treeObject["nodes"] as? [[String: Any]] {
            let treeResources = nodes.compactMap(parseResource)
            resources = mergeResources(base: resources, overrides: treeResources)
        }
        let allImages = mergeStrings(summaryImages, resources.flatMap(\.images))
        return ArgoCDApplicationSnapshot(
            name: name,
            syncStatus: string(sync?["status"]) ?? "",
            healthStatus: string(health?["status"]) ?? "",
            operationPhase: string(operation?["phase"]),
            operationMessage: string(operation?["message"]),
            images: allImages,
            resources: resources
        )
    }

    /// Evaluates whether the application finished syncing and the configured
    /// container/workload resources reported healthy.
    public func deploymentReadiness(
        targetName: String,
        notBefore: Date? = nil
    ) -> ArgoCDDeploymentReadiness {
        let phase = operationPhase?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if ["failed", "error", "terminating"].contains(phase) {
            let detail = operationMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .failed(detail.isEmpty ? (operationPhase ?? "") : detail)
        }
        if !syncStatus.lowercased().isEmpty, syncStatus.lowercased() != "synced" {
            return .waiting(.notSynced(syncStatus))
        }
        if !healthStatus.lowercased().isEmpty, healthStatus.lowercased() != "healthy" {
            return .waiting(.notHealthy(healthStatus))
        }
        if phase == "running" || (!phase.isEmpty && phase != "succeeded") {
            return .waiting(.operationRunning)
        }
        if syncStatus.isEmpty || healthStatus.isEmpty {
            return .waiting(.notHealthy(healthStatus))
        }

        let target = targetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return .ready }
        let targetLower = target.lowercased()
        let pods = resources.filter { resource in
            resource.kind.lowercased() == "pod" && matches(resource, target: targetLower)
        }
        if !pods.isEmpty {
            let timedPods = pods.filter { $0.createdAt != nil }
            let relevantPods: [ArgoCDResourceStatus]
            if let notBefore, !timedPods.isEmpty {
                let threshold = notBefore.addingTimeInterval(-30)
                let fresh = timedPods.filter { ($0.createdAt ?? .distantPast) >= threshold }
                guard !fresh.isEmpty else {
                    return .waiting(.waitingFreshTarget(target))
                }
                relevantPods = fresh
            } else {
                relevantPods = pods
            }
            let allHealthy = relevantPods.allSatisfy { resource in
                (resource.healthStatus ?? "").lowercased() == "healthy"
            }
            return allHealthy ? .ready : .waiting(.targetNotHealthy(target))
        }
        let workloads = resources.filter { resource in
            Self.workloadKinds.contains(resource.kind.lowercased())
                && matches(resource, target: targetLower)
        }
        if !workloads.isEmpty {
            let allHealthy = workloads.allSatisfy { resource in
                (resource.healthStatus ?? "").lowercased() == "healthy"
            }
            return allHealthy ? .ready : .waiting(.targetNotHealthy(target))
        }
        return .waiting(.waitingTarget(target))
    }

    private static let workloadKinds: Set<String> = [
        "deployment", "statefulset", "daemonset", "replicaset", "job", "cronjob",
    ]

    private func matches(_ resource: ArgoCDResourceStatus, target: String) -> Bool {
        if resource.name.lowercased().contains(target) { return true }
        if let namespace = resource.namespace?.lowercased(), namespace.contains(target) { return true }
        return resource.images.contains { $0.lowercased().contains(target) }
    }

    private static func parseResources(_ value: Any?) -> [ArgoCDResourceStatus] {
        guard let items = value as? [[String: Any]] else { return [] }
        return items.compactMap(parseResource)
    }

    private static func parseResource(_ item: [String: Any]) -> ArgoCDResourceStatus? {
        let kind = string(item["kind"]) ?? ""
        let name = string(item["name"]) ?? string((item["metadata"] as? [String: Any])?["name"]) ?? ""
        guard !kind.isEmpty, !name.isEmpty else { return nil }
        let namespace = string(item["namespace"])
            ?? string((item["metadata"] as? [String: Any])?["namespace"])
        let health = item["health"]
        let healthStatus: String?
        if let healthObject = health as? [String: Any] {
            healthStatus = string(healthObject["status"])
        } else {
            healthStatus = string(health)
        }
        let syncStatus = string(item["status"]) ?? string(item["syncStatus"])
        let metadata = item["metadata"] as? [String: Any]
        let createdRaw = item["createdAt"]
            ?? item["creationTimestamp"]
            ?? metadata?["creationTimestamp"]
        return ArgoCDResourceStatus(
            kind: kind,
            name: name,
            namespace: namespace,
            syncStatus: syncStatus,
            healthStatus: healthStatus,
            images: stringArray(item["images"]),
            createdAt: parseDate(createdRaw)
        )
    }

    private static func mergeResources(
        base: [ArgoCDResourceStatus],
        overrides: [ArgoCDResourceStatus]
    ) -> [ArgoCDResourceStatus] {
        func key(_ resource: ArgoCDResourceStatus) -> String {
            "\(resource.kind.lowercased())|\(resource.namespace ?? "")|\(resource.name.lowercased())"
        }
        var result = Dictionary(uniqueKeysWithValues: base.map { (key($0), $0) })
        for resource in overrides {
            let id = key(resource)
            if let existing = result[id] {
                result[id] = ArgoCDResourceStatus(
                    kind: existing.kind,
                    name: existing.name,
                    namespace: existing.namespace,
                    syncStatus: resource.syncStatus ?? existing.syncStatus,
                    healthStatus: resource.healthStatus ?? existing.healthStatus,
                    images: mergeStrings(existing.images, resource.images),
                    createdAt: resource.createdAt ?? existing.createdAt
                )
            } else {
                result[id] = resource
            }
        }
        return result.values.sorted {
            if $0.kind != $1.kind { return $0.kind < $1.kind }
            if $0.name != $1.name { return $0.name < $1.name }
            return ($0.namespace ?? "") < ($1.namespace ?? "")
        }
    }

    private static func string(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stringArray(_ value: Any?) -> [String] {
        guard let items = value as? [Any] else {
            return string(value).map { [$0] } ?? []
        }
        return items.compactMap { string($0) }
    }


    private static func parseDate(_ value: Any?) -> Date? {
        if let number = value as? NSNumber {
            let raw = number.doubleValue
            guard raw > 0 else { return nil }
            return Date(timeIntervalSince1970: raw > 1_000_000_000_000 ? raw / 1000 : raw)
        }
        guard let string = string(value) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    private static func mergeStrings(_ lhs: [String], _ rhs: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in lhs + rhs where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }
}
