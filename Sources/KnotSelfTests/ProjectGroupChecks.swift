import Foundation
import PlatformKit

/// Self checks for persisted project-group state.
public enum ProjectGroupChecks {
    public static func run(_ c: Checker) async {
        await c.run("ProjectGroupStore") {
            let suiteName = "KnotSelfTests.ProjectGroupStore.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suiteName) else {
                c.check("UserDefaults suite available", false)
                return
            }
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let store = ProjectGroupStore(defaults: defaults)

            let empty = store.load()
            c.check("initial project groups empty", empty.groups.isEmpty)
            c.check("initial assignments empty", empty.assignments.isEmpty)
            c.check("initial collapsed empty", empty.collapsedGroupIDs.isEmpty)

            let first = ProjectGroup(name: "  需求A  ")
            let second = ProjectGroup(id: UUID(), name: "需求B")
            store.save(ProjectGroupState(
                groups: [first, second],
                assignments: [
                    "/repo/a": first.id,
                    "/repo/b": first.id,
                    "/repo/c": second.id,
                ],
                collapsedGroupIDs: [first.id]
            ))

            let loaded = store.load()
            c.equal("groups round trip count", loaded.groups.count, 2)
            c.equal("group name trimmed", loaded.groups.first?.name, "需求A")
            c.equal("assignment for project A", loaded.assignments["/repo/a"], first.id)
            c.equal("assignment for project C", loaded.assignments["/repo/c"], second.id)
            c.check("collapsed group persisted", loaded.collapsedGroupIDs.contains(first.id))

            // Unknown groups and blank names/keys are sanitized on save/load.
            store.save(ProjectGroupState(
                groups: [
                    ProjectGroup(id: first.id, name: "   "),
                    ProjectGroup(id: second.id, name: "需求B"),
                    ProjectGroup(id: second.id, name: "重复ID"),
                ],
                assignments: [
                    "/repo/b": second.id,
                    "/repo/orphan": UUID(),
                    "": second.id,
                ],
                collapsedGroupIDs: [first.id, second.id, UUID()]
            ))
            let sanitized = store.load()
            c.equal("blank/duplicate groups skipped", sanitized.groups.count, 1)
            c.equal("kept first valid group", sanitized.groups.first?.id, second.id)
            c.equal("orphan assignment dropped", sanitized.assignments["/repo/orphan"], nil)
            c.equal("empty key assignment dropped", sanitized.assignments[""], nil)
            c.equal("valid assignment kept", sanitized.assignments["/repo/b"], second.id)
            c.check("collapsed filters invalid groups", sanitized.collapsedGroupIDs == [second.id])

            store.save(ProjectGroupState())
            c.check("saving empty state removes groups key", defaults.object(forKey: ProjectGroupStore.groupsKey) == nil)
            c.check("saving empty state removes assignments key", defaults.object(forKey: ProjectGroupStore.assignmentsKey) == nil)
            c.check("saving empty state removes collapsed key", defaults.object(forKey: ProjectGroupStore.collapsedKey) == nil)
        }
    }
}
