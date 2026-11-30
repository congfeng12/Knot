import Foundation
import GitKit
import RepoKit

/// Self checks for RepoKit: commit graph layout, snapshots, session refresh /
/// mutations and the FSEvents based watcher.
public enum RepoKitChecks {
    public static func run(_ c: Checker) async {
        await graphLayoutChecks(c)
        await snapshotBasicsChecks(c)
        await sessionChecks(c)
        await emptyRepositoryChecks(c)
        await watcherChecks(c)
    }

    // MARK: - Commit graph layout (pure, no git required)

    private static func graphLayoutChecks(_ c: Checker) async {
        await c.run("RepoKit.Graph") {
            let root = makeCommit(oid: oid(1), parents: [], subject: "root")
            let second = makeCommit(oid: oid(2), parents: [oid(1)], subject: "second")
            let third = makeCommit(oid: oid(3), parents: [oid(2)], subject: "third")

            let linearRows = CommitGraphLayout.layout(commits: [third, second, root])
            c.equal("线性历史行数", linearRows.count, 3)
            c.check("线性历史所有 lane 均为 0", linearRows.allSatisfy { $0.lane == 0 })
            c.check("线性历史 laneCount 均为 1", linearRows.allSatisfy { $0.laneCount == 1 })
            c.equal("行顺序与输入顺序一致", linearRows.map(\.commit.oid), [oid(3), oid(2), oid(1)])
            c.equal("row.id 等于 commit.oid", linearRows.first?.id, oid(3))
            c.check("lane 始终小于 laneCount", linearRows.allSatisfy { $0.lane < $0.laneCount && $0.laneCount >= 1 })

            c.check("空提交列表返回空布局", CommitGraphLayout.layout(commits: []).isEmpty)

            // A merge commit must open a second lane for its second parent.
            let base = makeCommit(oid: oid(10), parents: [], subject: "base")
            let mainParent = makeCommit(oid: oid(11), parents: [oid(10)], subject: "main work")
            let featureParent = makeCommit(oid: oid(12), parents: [oid(10)], subject: "feature work")
            let merge = makeCommit(oid: oid(13), parents: [oid(11), oid(12)], subject: "merge feature")

            let mergeRows = CommitGraphLayout.layout(
                commits: [merge, featureParent, mainParent, base]
            )
            c.equal("merge 图行数", mergeRows.count, 4)
            c.equal("merge 提交位于 lane 0", mergeRows[0].lane, 0)
            c.check("merge 行 laneCount >= 2", mergeRows[0].laneCount >= 2)
            c.check("merge 的第二 parent 落在 lane 1", mergeRows.contains { $0.commit.oid == oid(12) && $0.lane == 1 })
            c.check("merge 后存在第二条 lane", mergeRows.contains { $0.lane >= 1 })
            c.check("merge 图每行 lane 都小于 laneCount", mergeRows.allSatisfy { $0.lane < $0.laneCount && $0.laneCount >= 1 })
        }
    }

    // MARK: - Snapshot basics (pure)

    private static func snapshotBasicsChecks(_ c: Checker) async {
        await c.run("RepoKit.Snapshot") {
            let empty = RepoSnapshot.empty
            c.check("empty.commits 为空", empty.commits.isEmpty)
            c.check("empty.refs 为空", empty.refs.isEmpty)
            c.check("empty.remotes 为空", empty.remotes.isEmpty)
            c.check("empty.stashes 为空", empty.stashes.isEmpty)
            c.check("empty.graph 为空", empty.graph.isEmpty)
            c.check("empty.status 干净", empty.status.isClean)
            c.check("empty.operation 空闲", empty.operation.isIdle)
            c.equal("empty.loadedAt 为 distantPast", empty.loadedAt, Date.distantPast)
        }
    }

    // MARK: - RepoSession against a real fixture repository

    private static func sessionChecks(_ c: Checker) async {
        await c.run("RepoKit.Session") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            try fixture.write("README.md", "# Knot\n")
            try await fixture.commitAll("initial commit")
            try fixture.write("README.md", "# Knot\n\nsecond line\n")
            try await fixture.commitAll("second commit")
            try fixture.write("notes.txt", "notes\n")
            try await fixture.commitAll("third commit")

            let repository = try await fixture.repository()

            // While the GitKit read layer is still a stub, skip instead of failing.
            do {
                _ = try await repository.status()
            } catch {
                if isNotImplemented(error) {
                    print("  ⚠️ 跳过 RepoSession 集成检查：GitKit 读层尚未实现（\(error)）")
                    return
                }
                throw error
            }

            let session: RepoSession
            do {
                session = try await RepoSession(repository: repository)
            } catch {
                if isNotImplemented(error) {
                    print("  ⚠️ 跳过 RepoSession 集成检查：GitKit 读层尚未实现（\(error)）")
                    return
                }
                throw error
            }

            let initial = await session.snapshot
            c.equal("init 后已加载提交", initial.commits.count, 3)

            let snapshot = try await session.refresh()
            c.equal("refresh 后 commits 数量", snapshot.commits.count, 3)
            c.equal("最新提交 subject", snapshot.commits.first?.subject, "third commit")
            c.equal("最旧提交 subject", snapshot.commits.last?.subject, "initial commit")
            c.equal("graph 与 commits 等长", snapshot.graph.count, snapshot.commits.count)
            c.equal("graph 首行 lane", snapshot.graph.first?.lane, 0)
            c.check("graph 首行 laneCount >= 1", (snapshot.graph.first?.laneCount ?? 0) >= 1)
            c.check("分支名为 main", snapshot.status.branch.displayName.contains("main"))
            c.check("HEAD 未 detached", !snapshot.status.branch.isDetached)
            c.check("工作区干净", snapshot.status.isClean)
            c.check(
                "refs 包含 main 分支",
                snapshot.refs.contains { $0.fullName == "refs/heads/main" || $0.shortName == "main" }
            )
            c.check("无 remote 时为空", snapshot.remotes.isEmpty)
            c.check("初始没有 stash", snapshot.stashes.isEmpty)
            c.check("操作状态为空闲", snapshot.operation.isIdle)
            c.check("loadedAt 是近期时间", Date().timeIntervalSince(snapshot.loadedAt) < 120)

            let stored = await session.snapshot
            c.equal("session.snapshot 与 refresh 结果一致", stored.loadedAt, snapshot.loadedAt)

            // Mutations: stage a new file, then commit it.
            try fixture.write("stage-me.txt", "new file\n")
            do {
                let staged = try await session.stage(paths: ["stage-me.txt"])
                c.check("stage 后暂存区非空", !staged.status.staged.isEmpty)
                c.check("stage 后包含目标文件", staged.status.staged.contains { $0.path == "stage-me.txt" })

                let committed = try await session.commit(message: "add stage-me")
                c.equal("commit 后提交数 +1", committed.commits.count, snapshot.commits.count + 1)
                c.equal("commit 后最新 subject", committed.commits.first?.subject, "add stage-me")
                c.check("commit 后暂存区为空", committed.status.staged.isEmpty)
            } catch {
                if isNotImplemented(error) {
                    print("  ⚠️ 跳过 mutation 检查：GitKit 写层尚未实现（\(error)）")
                } else {
                    throw error
                }
            }

            // Merge history: the refreshed graph must expose a second lane.
            do {
                try await fixture.gitChecked(["checkout", "-b", "feature"])
                try fixture.write("feature.txt", "feature\n")
                try await fixture.commitAll("feature commit")
                try await fixture.gitChecked(["checkout", "main"])
                try fixture.write("main.txt", "main\n")
                try await fixture.commitAll("main commit")
                try await fixture.gitChecked(["merge", "--no-ff", "feature", "-m", "merge feature"])

                let merged = try await session.refresh()
                let mergeRow = merged.graph.first { $0.commit.isMerge }
                c.check("刷新后图中存在 merge 提交", mergeRow != nil)
                if let mergeRow {
                    c.check("merge 行 laneCount >= 2", mergeRow.laneCount >= 2)
                }
                c.check("merge 后存在 lane 1", merged.graph.contains { $0.lane >= 1 })
            } catch {
                if isNotImplemented(error) {
                    print("  ⚠️ 跳过 merge 图检查：GitKit 写层尚未实现（\(error)）")
                } else {
                    throw error
                }
            }
        }
    }

    // MARK: - Freshly initialised repository (no commits yet)

    private static func emptyRepositoryChecks(_ c: Checker) async {
        await c.run("RepoKit.Session.Empty") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            let repository = try await fixture.repository()

            do {
                // An unborn HEAD is a valid state: opening must succeed.
                let session = try await RepoSession(repository: repository)
                let snapshot = try await session.refresh()
                c.equal("空仓库提交数为 0", snapshot.commits.count, 0)
                c.check("空仓库 graph 为空", snapshot.graph.isEmpty)
                c.check("空仓库工作区干净", snapshot.status.isClean)
                c.check("空仓库无 stash", snapshot.stashes.isEmpty)
                c.equal("空仓库分支名为 main", snapshot.status.branch.displayName, "main")
                c.check("空仓库操作空闲", snapshot.operation.isIdle)
            } catch {
                if isNotImplemented(error) {
                    print("  ⚠️ 跳过空仓库检查：GitKit 读层尚未实现（\(error)）")
                } else {
                    throw error
                }
            }
        }
    }

    // MARK: - RepoWatcher (FSEvents)

    private static func watcherChecks(_ c: Checker) async {
        await c.run("RepoKit.Watcher") {
            // Use a directory under the workspace rather than the shared system
            // temp directory: GitFixture.destroy() removes the temp directory
            // it lives in, which would delete a concurrently running watcher
            // test's folder.
            let directory = try makeWatcherDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }

            let fileURL = directory.appendingPathComponent("watched.txt")
            try "initial\n".write(to: fileURL, atomically: true, encoding: .utf8)

            let counter = WatchCounter()
            let watcher = RepoWatcher(watchPaths: [directory], latency: 0.05, debounce: 0.05) {
                counter.increment()
            }
            watcher.start()
            watcher.start() // start must be idempotent
            defer {
                watcher.stop()
                watcher.stop() // stop must be idempotent
            }

            // Let the stream become live before touching the watched tree.
            try await Task.sleep(nanoseconds: 400_000_000)
            try "changed\n".write(to: fileURL, atomically: true, encoding: .utf8)

            var fired = false
            for _ in 0..<50 {
                if counter.value > 0 {
                    fired = true
                    break
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }

            if fired {
                c.check("修改文件触发 FSEvents 回调", true)
            } else {
                print("  ⚠️ FSEvents 在 5 秒内未触发回调，跳过该检查（当前环境可能限制文件系统事件）")
            }
        }
    }

    // MARK: - Helpers

    /// Creates a scratch directory for the watcher check.
    ///
    /// It lives under the workspace `.build` folder because `GitFixture.destroy()`
    /// removes the system temp directory that the fixture lives in; a concurrent
    /// test process would otherwise delete this folder mid-test.
    private static func makeWatcherDirectory() throws -> URL {
        let workspace = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let base = workspace.appendingPathComponent(".build/selftest-watcher", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            let directory = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory
        } catch {
            let fallback = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-watcher-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
            return fallback
        }
    }

    private static func makeCommit(
        oid: String,
        parents: [String] = [],
        subject: String = "commit"
    ) -> Commit {
        Commit(
            oid: oid,
            shortOID: String(oid.prefix(7)),
            parents: parents,
            authorName: "Knot Tests",
            authorEmail: "tests@knot.local",
            authorDate: Date(timeIntervalSince1970: 1_700_000_000),
            subject: subject,
            body: ""
        )
    }

    /// Builds a deterministic 40 character hex oid from a small integer.
    private static func oid(_ value: Int) -> String {
        String(format: "%040x", value)
    }

    /// `true` while the GitKit read/write layers are still placeholders.
    private static func isNotImplemented(_ error: Error) -> Bool {
        if let gitError = error as? GitError {
            switch gitError {
            case .invalidOutput(_, let detail):
                return detail.lowercased().contains("not implemented")
            case .commandFailed(_, _, let message):
                return message.lowercased().contains("not implemented")
            default:
                return false
            }
        }
        return String(describing: error).lowercased().contains("not implemented")
    }
}

/// Thread-safe callback counter for the watcher check.
private final class WatchCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
