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

        await c.run("WorktreeProjectGrouping") {
            let a = UUID()
            let b = UUID()
            let cID = UUID()
            let d = UUID()
            let e = UUID()
            let repoKey = WorktreeProjectGrouping.normalizedKey("/repo/.git")
            let otherKey = WorktreeProjectGrouping.normalizedKey("/other/.git")
            let tabs = [
                WorktreeProjectGrouping.Tab(id: a, commonGitDirectoryPath: "/repo/.git", isLinkedWorktree: false),
                WorktreeProjectGrouping.Tab(id: b, commonGitDirectoryPath: "/repo/.git", isLinkedWorktree: true),
                WorktreeProjectGrouping.Tab(id: cID, commonGitDirectoryPath: "/other/.git", isLinkedWorktree: true),
                WorktreeProjectGrouping.Tab(id: d, commonGitDirectoryPath: "/repo/.git", isLinkedWorktree: true),
                WorktreeProjectGrouping.Tab(id: e, commonGitDirectoryPath: "/other/.git", isLinkedWorktree: false),
            ]
            let disabled = WorktreeProjectGrouping.ungroupedEntries(tabs, enabled: false)
            c.equal("关闭合并时保持全部标签顺序", disabled, [.tab(a), .tab(b), .tab(cID), .tab(d), .tab(e)])
            let grouped = WorktreeProjectGrouping.ungroupedEntries(tabs, enabled: true)
            c.equal(
                "开启合并时同仓库 worktree 在主项目位置聚合",
                grouped,
                [
                    .group(key: repoKey, members: [a, b, d]),
                    .group(key: otherKey, members: [cID, e]),
                ]
            )
            let loneLinked = WorktreeProjectGrouping.ungroupedEntries(
                [WorktreeProjectGrouping.Tab(id: cID, commonGitDirectoryPath: "/other/.git", isLinkedWorktree: true)],
                enabled: true
            )
            c.equal("单个 worktree 不生成分组", loneLinked, [.tab(cID)])
            let mainOnly = WorktreeProjectGrouping.ungroupedEntries([tabs[0]], enabled: true)
            c.equal("仅有主项目时不分组", mainOnly, [.tab(a)])
            c.equal(
                "由 common git dir 推导主仓库名称",
                WorktreeProjectGrouping.repositoryName(fromCommonGitDirectoryPath: "/path/main/.git"),
                "main"
            )
            c.check(
                "工作树图标与项目组图标不同",
                WorktreeProjectGrouping.systemImage != ProjectGroup.systemImage
            )
        }

        await c.run("ProjectColumnSortOrder") {
            let a = UUID()
            let b = UUID()
            let cID = UUID()
            let d = UUID()
            let old = Date(timeIntervalSince1970: 100)
            let recent = Date(timeIntervalSince1970: 300)
            let middle = Date(timeIntervalSince1970: 200)
            let entries = [
                ProjectColumnSortOrder.Entry(id: a, lastFileChange: old),
                ProjectColumnSortOrder.Entry(id: b, lastFileChange: nil),
                ProjectColumnSortOrder.Entry(id: cID, lastFileChange: recent),
                ProjectColumnSortOrder.Entry(id: d, lastFileChange: middle),
            ]
            c.equal(
                "打开顺序保持输入顺序",
                ProjectColumnSortOrder.ordered(entries, order: .openOrder),
                [a, b, cID, d]
            )
            c.equal(
                "最近文件变动按时间倒序且无时间置底",
                ProjectColumnSortOrder.ordered(entries, order: .recentFileChange),
                [cID, d, a, b]
            )
            let tieEntries = [
                ProjectColumnSortOrder.Entry(id: a, lastFileChange: recent),
                ProjectColumnSortOrder.Entry(id: b, lastFileChange: recent),
                ProjectColumnSortOrder.Entry(id: cID, lastFileChange: nil),
                ProjectColumnSortOrder.Entry(id: d, lastFileChange: nil),
            ]
            c.equal(
                "相同时间与无时间项目保持原始顺序",
                ProjectColumnSortOrder.ordered(tieEntries, order: .recentFileChange),
                [a, b, cID, d]
            )
        }
    }
}
