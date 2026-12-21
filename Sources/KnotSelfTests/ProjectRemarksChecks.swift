import Foundation
import PlatformKit

/// Self checks for project naming precedence and persisted custom remarks.
public enum ProjectRemarksChecks {
    public static func run(_ c: Checker) async {
        await c.run("ProjectDisplayNameResolver") {
            let folderFirst = ProjectDisplayNameResolver.resolve(
                folderName: "cf_2026_q4_056",
                serviceName: "dingteam-apps-perf",
                remark: nil
            )
            c.equal("folder name is primary without remark", folderFirst.primary, "cf_2026_q4_056")
            c.equal("remote repository name is secondary", folderFirst.secondary, "dingteam-apps-perf")

            let sameName = ProjectDisplayNameResolver.resolve(
                folderName: "Knot",
                serviceName: "knot",
                remark: nil
            )
            c.equal("matching folder and service shows one line", sameName.primary, "Knot")
            c.equal("matching folder and service has no secondary", sameName.secondary, nil)

            let remarked = ProjectDisplayNameResolver.resolve(
                folderName: "cf_2026_q4_056",
                serviceName: "dingteam-apps-perf",
                remark: "  绩效后端  "
            )
            c.equal("trimmed remark becomes primary", remarked.primary, "绩效后端")
            c.equal("remote name stays secondary with remark", remarked.secondary, "dingteam-apps-perf")

            let remarkOnly = ProjectDisplayNameResolver.resolve(
                folderName: "cf_2026_q4_056",
                serviceName: nil,
                remark: "绩效后端"
            )
            c.equal("remark without service becomes primary", remarkOnly.primary, "绩效后端")
            c.equal("actual folder stays visible without service", remarkOnly.secondary, "cf_2026_q4_056")

            let remarkMatchesService = ProjectDisplayNameResolver.resolve(
                folderName: "cf_2026_q4_056",
                serviceName: "绩效后端",
                remark: "绩效后端"
            )
            c.equal("remark matching service remains primary", remarkMatchesService.primary, "绩效后端")
            c.equal("actual folder shown when remark matches service", remarkMatchesService.secondary, "cf_2026_q4_056")

            let blankRemark = ProjectDisplayNameResolver.resolve(
                folderName: "cf_2026_q4_056",
                serviceName: " ",
                remark: "   "
            )
            c.equal("blank remark falls back to folder", blankRemark.primary, "cf_2026_q4_056")
            c.equal("blank service has no secondary", blankRemark.secondary, nil)

            let sameRemark = ProjectDisplayNameResolver.resolve(
                folderName: "Knot",
                serviceName: "other",
                remark: "knot"
            )
            c.equal("remark differing only by case from folder remains primary", sameRemark.primary, "knot")
            c.equal("distinct remote name still appears secondary", sameRemark.secondary, "other")
        }

        await c.run("ProjectRemarkStore") {
            let suiteName = "KnotSelfTests.ProjectRemarkStore.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suiteName) else {
                c.check("UserDefaults suite available", false)
                return
            }
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let store = ProjectRemarkStore(defaults: defaults)

            c.equal("initial store is empty", store.load(), [:])

            store.save([
                "/repo/a": "  工作项目  ",
                "/repo/b": "   ",
                "": "ignored",
            ])
            let loaded = store.load()
            c.equal("remark saved for opaque key", loaded["/repo/a"], "工作项目")
            c.equal("blank remark omitted", loaded["/repo/b"], nil)
            c.equal("empty key omitted", loaded[""], nil)
            c.equal("loaded map has only valid entries", loaded.count, 1)

            defaults.set(["raw": "  Raw Note  ", "empty": "   "], forKey: ProjectRemarkStore.storageKey)
            let rawLoaded = store.load()
            c.equal("loaded raw remark trimmed", rawLoaded["raw"], "Raw Note")
            c.equal("loaded blank raw remark skipped", rawLoaded["empty"], nil)

            store.save([:])
            c.equal("saving empty remarks clears entries", store.load(), [:] as [String: String])
            c.check(
                "saving empty remarks removes defaults key",
                defaults.object(forKey: ProjectRemarkStore.storageKey) == nil
            )
        }
    }
}
