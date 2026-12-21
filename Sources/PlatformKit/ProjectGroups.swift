import Foundation

/// A user-defined requirement/project group shown in the project column.
public struct ProjectGroup: Identifiable, Codable, Equatable, Hashable, Sendable {
    /// Shared SF Symbol used by the project group header, editor and menus.
    public static let systemImage = "square.stack.3d.up.fill"

    public let id: UUID
    public var name: String

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }
}

/// Persisted project grouping state: ordered groups, canonical project-path
/// assignment map, and collapsed group identifiers.
public struct ProjectGroupState: Equatable, Sendable {
    public var groups: [ProjectGroup]
    public var assignments: [String: UUID]
    public var collapsedGroupIDs: Set<UUID>

    public init(
        groups: [ProjectGroup] = [],
        assignments: [String: UUID] = [:],
        collapsedGroupIDs: Set<UUID> = []
    ) {
        self.groups = groups
        self.assignments = assignments
        self.collapsedGroupIDs = collapsedGroupIDs
    }
}

/// Persists project groups, canonical-path assignments and collapsed state in
/// UserDefaults. WorkspaceSnapshotStore backs the same keys for app updates.
public struct ProjectGroupStore {
    public static let groupsKey = "knot.projectGroups"
    public static let assignmentsKey = "knot.projectGroupAssignments"
    public static let collapsedKey = "knot.projectGroupCollapsed"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> ProjectGroupState {
        var groups: [ProjectGroup] = []
        var seenIDs = Set<UUID>()
        if let rawGroups = defaults.array(forKey: Self.groupsKey) as? [[String: Any]] {
            for item in rawGroups {
                guard let idText = item["id"] as? String,
                      let id = UUID(uuidString: idText),
                      let rawName = item["name"] as? String else { continue }
                let trimmedName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedName.isEmpty, seenIDs.insert(id).inserted else { continue }
                groups.append(ProjectGroup(id: id, name: trimmedName))
            }
        }

        let validIDs = Set(groups.map(\.id))
        var assignments: [String: UUID] = [:]
        if let rawAssignments = defaults.dictionary(forKey: Self.assignmentsKey) as? [String: String] {
            for (key, value) in rawAssignments {
                guard !key.isEmpty,
                      let groupID = UUID(uuidString: value),
                      validIDs.contains(groupID) else { continue }
                assignments[key] = groupID
            }
        }

        var collapsed = Set<UUID>()
        if let rawCollapsed = defaults.array(forKey: Self.collapsedKey) as? [String] {
            for value in rawCollapsed {
                guard let id = UUID(uuidString: value), validIDs.contains(id) else { continue }
                collapsed.insert(id)
            }
        }
        return ProjectGroupState(
            groups: groups,
            assignments: assignments,
            collapsedGroupIDs: collapsed
        )
    }

    public func save(_ state: ProjectGroupState) {
        var cleanedGroups: [ProjectGroup] = []
        var seenIDs = Set<UUID>()
        for group in state.groups {
            let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seenIDs.insert(group.id).inserted else { continue }
            cleanedGroups.append(ProjectGroup(id: group.id, name: name))
        }
        let validIDs = Set(cleanedGroups.map(\.id))

        if cleanedGroups.isEmpty {
            defaults.removeObject(forKey: Self.groupsKey)
        } else {
            defaults.set(
                cleanedGroups.map { ["id": $0.id.uuidString, "name": $0.name] },
                forKey: Self.groupsKey
            )
        }

        var cleanedAssignments: [String: String] = [:]
        for (key, groupID) in state.assignments {
            guard !key.isEmpty, validIDs.contains(groupID) else { continue }
            cleanedAssignments[key] = groupID.uuidString
        }
        if cleanedAssignments.isEmpty {
            defaults.removeObject(forKey: Self.assignmentsKey)
        } else {
            defaults.set(cleanedAssignments, forKey: Self.assignmentsKey)
        }

        let cleanedCollapsed = state.collapsedGroupIDs
            .filter { validIDs.contains($0) }
            .map(\.uuidString)
            .sorted()
        if cleanedCollapsed.isEmpty {
            defaults.removeObject(forKey: Self.collapsedKey)
        } else {
            defaults.set(cleanedCollapsed, forKey: Self.collapsedKey)
        }
    }
}
