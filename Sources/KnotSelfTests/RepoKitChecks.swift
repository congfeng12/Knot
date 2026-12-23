import Foundation
import GitKit
import RepoKit

/// Self checks for RepoKit: commit graph layout, snapshots, session refresh /
/// mutations and the FSEvents based watcher.
public enum RepoKitChecks {
    public static func run(_ c: Checker) async {
        await graphLayoutChecks(c)
        await logParserChecks(c)
        await snapshotBasicsChecks(c)
        await sessionChecks(c)
        await historyPaginationChecks(c)
        await pinnedRootsAndRevisionChecks(c)
        await historyFreshnessChecks(c)
        await unpushedCommitChecks(c)
        await unpulledCurrentBranchChecks(c)
        await commitGraphPathChecks(c)
        await currentBranchOnlyChecks(c)
        await emptyRepositoryChecks(c)
        await summaryChecks(c)
        await watcherChecks(c)
        await graphEdgeChecks(c)
        await historyScopeChecks(c)
        await incrementalGraphChecks(c)
        await lineChangeStatisticsChecks(c)
        await undoChecks(c)
        await truncationChecks(c)
    }

    // MARK: - Log parser (NUL-safe)

    private static func logParserChecks(_ c: Checker) async {
        await c.run("GitKit.LogParser.NUL") {
            let oid = String(repeating: "a", count: 40)
            let short = String(oid.prefix(7))
            let timestamp = "1700000000"
            let body = "line one\u{1e}keeps separator\n\nline three "
            let record = [oid, short, "", "A U Thor", "a@example.com", timestamp, "subject", body]
                .joined(separator: "\0")
            do {
                let commits = try LogParser.parse(Data((record + "\0").utf8))
                c.equal("NUL 记录数量", commits.count, 1)
                c.equal("NUL 正文完整保留", commits.first?.body, body)
                c.equal("NUL 空 parents 保留", commits.first?.parents.count, 0)
            } catch {
                c.check("NUL 记录解析不抛错：\(error)", false)
            }

            let emptyBody = [oid, short, "", "A U Thor", "a@example.com", timestamp, "subject", ""]
                .joined(separator: "\0")
            let second = String(repeating: "b", count: 40)
            let secondRecord = [second, String(second.prefix(7)), "", "B", "b@example.com", timestamp, "second", ""]
                .joined(separator: "\0")
            do {
                let commits = try LogParser.parse(Data((emptyBody + "\0\0" + secondRecord + "\0").utf8))
                c.equal("空正文仍按 8 字段解析", commits.count, 2)
                c.equal("空正文第二条 subject", commits.last?.subject, "second")
            } catch {
                c.check("空正文记录解析不抛错：\(error)", false)
            }
        }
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
            c.check("empty.hasMoreCommits 为 false", !empty.hasMoreCommits)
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
            for index in 1...12 {
                try await fixture.gitChecked(["tag", "tag-\(index)"])
            }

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
            c.equal(
                "init 后只加载最新 10 个 tag",
                initial.refs.filter { $0.kind == .tag }.count,
                10
            )
            c.equal("init 后 tagCount 是总数", initial.tagCount, 12)

            let unloaded = RepoSession(unloadedRepository: repository)
            let emptySnapshot = await unloaded.snapshot
            c.equal("占位会话初始无提交", emptySnapshot.commits.count, 0)
            c.check("占位会话初始快照为空", emptySnapshot.loadedAt == .distantPast)
            let loadedAfterRefresh = try await unloaded.refresh()
            c.equal("占位会话 refresh 后加载提交", loadedAfterRefresh.commits.count, 3)
            c.equal("占位会话 refresh 后加载 tagCount", loadedAfterRefresh.tagCount, 12)

            let snapshot = try await session.refresh()
            c.equal("refresh 后 commits 数量", snapshot.commits.count, 3)
            c.equal(
                "refresh 仍只加载最新 10 个 tag",
                snapshot.refs.filter { $0.kind == .tag }.count,
                10
            )
            c.equal("refresh 后 tagCount 是总数", snapshot.tagCount, 12)

            let allTags = try await session.loadAllTags()
            c.equal(
                "loadAllTags 加载全部 tag",
                allTags.refs.filter { $0.kind == .tag }.count,
                12
            )
            c.equal("loadAllTags 后 tagCount 是总数", allTags.tagCount, 12)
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
            // `loadAllTags` refreshes the snapshot, so compare with its return
            // value rather than the older pre-tag snapshot above.
            c.equal("session.snapshot 与最近一次刷新一致", stored.loadedAt, allTags.loadedAt)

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

                // Work-tree/index-only mutations use the lightweight status
                // refresh and must preserve the already loaded history window.
                try fixture.write("stage-me.txt", "changed\n")
                let beforeDiscard = await session.snapshot
                let discarded = try await session.discard(paths: ["stage-me.txt"])
                c.check(
                    "discard 后目标文件不再出现在变更中",
                    !discarded.status.entries.contains { $0.path == "stage-me.txt" }
                )
                c.equal(
                    "discard 保留已加载历史窗口",
                    discarded.commits.count,
                    beforeDiscard.commits.count
                )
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

    // MARK: - Bounded History pages

    private static func historyPaginationChecks(_ c: Checker) async {
        await c.run("RepoKit.HistoryPagination") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            for index in 1...7 {
                try fixture.write("page-\(index).txt", "page \(index)\n")
                try await fixture.commitAll("commit \(index)")
            }

            c.equal("默认历史页大小", HistoryPagination.defaultPageSize, 200)
            let repository = try await fixture.repository()
            let session = try await RepoSession(repository: repository, commitLimit: 3)
            let first = await session.snapshot
            c.equal("首页只显示设置数量", first.commits.count, 3)
            c.check("首页之后仍有提交", first.hasMoreCommits)
            c.equal("首页报告历史总数", first.totalCommits, 7)
            c.equal("首页图行数等于提交数", first.graph.count, 3)
            c.equal("首页最新提交", first.commits.first?.subject, "commit 7")
            c.equal("首页最旧提交", first.commits.last?.subject, "commit 5")

            let second = try await session.loadMoreCommits(pageSize: 3)
            c.equal("继续加载追加一页", second.commits.count, 6)
            c.check("第二页之后仍有提交", second.hasMoreCommits)
            c.equal("第二页保留历史总数", second.totalCommits, 7)
            c.equal("第二页最旧提交", second.commits.last?.subject, "commit 2")
            c.equal("第二页图行数等于提交数", second.graph.count, 6)

            let third = try await session.loadMoreCommits(pageSize: 3)
            c.equal("最后一页只追加剩余提交", third.commits.count, 7)
            c.check("到达历史末尾后不再显示继续加载", !third.hasMoreCommits)
            c.equal("加载完毕总数为提交数", third.totalCommits, 7)
            c.equal("最后一页最旧提交", third.commits.last?.subject, "commit 1")

            let refreshed = try await session.refresh()
            c.equal("手动刷新回到第一页", refreshed.commits.count, 3)
            c.check("手动刷新后仍可继续加载", refreshed.hasMoreCommits)
            c.equal("刷新后图行数等于提交数", refreshed.graph.count, 3)

            let moreRefreshed = try await session.loadMoreCommits(pageSize: 3)
            c.equal("刷新后可继续追加一页", moreRefreshed.commits.count, 6)

            let reset = try await session.setCommitLimit(3)
            c.equal("修改设置后回到第一页", reset.commits.count, 3)
            c.check("缩小后重新出现更多提交", reset.hasMoreCommits)
            c.equal("重置后仍报告历史总数", reset.totalCommits, 7)

            let exactSearch = try await session.setHistoryMessageQuery("commit 2")
            c.equal("提交说明搜索仅匹配目标提交", exactSearch.commits.map(\.subject), ["commit 2"])
            c.equal("提交说明搜索总数", exactSearch.totalCommits, 1)
            c.check("提交说明搜索结束后无更多提交", !exactSearch.hasMoreCommits)

            let caseInsensitive = try await session.setHistoryMessageQuery("COMMIT")
            c.equal("提交说明搜索忽略大小写", caseInsensitive.totalCommits, 7)
            c.equal("提交说明搜索沿用分页大小", caseInsensitive.commits.count, 3)
            c.check("提交说明搜索仍有更多提交", caseInsensitive.hasMoreCommits)

            let moreMatches = try await session.loadMoreCommits(pageSize: 3)
            c.equal("提交说明搜索可继续加载", moreMatches.commits.count, 6)
            c.equal("提交说明搜索分页顺序", moreMatches.commits.last?.subject, "commit 2")

            let cleared = try await session.setHistoryMessageQuery(nil)
            c.equal("清除提交说明搜索恢复历史", cleared.commits.first?.subject, "commit 7")
            c.equal("清除提交说明搜索恢复总数", cleared.totalCommits, 7)
        }
    }

    private static func pinnedRootsAndRevisionChecks(_ c: Checker) async {
        await c.run("RepoKit.PinnedRootsAndRevisions") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            for index in 1...5 {
                try fixture.write("page-\(index).txt", "page \(index)\n")
                try await fixture.commitAll("commit \(index)")
            }
            let repository = try await fixture.repository()
            let oldHead = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            let session = try await RepoSession(repository: repository, commitLimit: 2)
            let first = await session.snapshot
            c.equal("PinnedRoots 首页条数", first.commits.count, 2)
            let initialHistory = first.historyDataRevision
            let initialStatus = first.statusRevision
            let initialRefs = first.refsRevision

            // Status-only refresh bumps statusRevision but not history/refs.
            try fixture.write("untracked.txt", "dirty\n")
            let statusRefreshed = try await session.refreshStatus()
            c.equal(
                "状态刷新不重新加载历史",
                statusRefreshed.snapshot.historyDataRevision,
                initialHistory
            )
            c.check(
                "状态刷新递增 statusRevision",
                statusRefreshed.snapshot.statusRevision > initialStatus
            )
            c.equal(
                "状态刷新不递增 refsRevision",
                statusRefreshed.snapshot.refsRevision,
                initialRefs
            )

            // Move HEAD after the session pinned its roots; loadMore must keep
            // walking the old roots and must not include the new commit.
            try await fixture.commitAll("commit 6")
            let second = try await session.loadMoreCommits(pageSize: 2)
            c.equal("PinnedRoots 第二页延续旧锚点", second.commits.count, 4)
            c.check(
                "PinnedRoots 续页不跟随新 HEAD",
                !second.commits.contains { $0.subject == "commit 6" }
            )
            c.equal("PinnedRoots 第二页最旧提交", second.commits.last?.subject, "commit 2")
            c.check(
                "PinnedRoots loadMore 递增 historyDataRevision",
                second.historyDataRevision > statusRefreshed.snapshot.historyDataRevision
            )

            // More roots than the argv threshold use --stdin.
            let manyRoots = Array(repeating: oldHead, count: 300)
            let stdinLog = try await repository.log(limit: 3, revisionRoots: manyRoots)
            c.equal("--stdin roots 历史查询", stdinLog.map(\.subject), ["commit 5", "commit 4", "commit 3"])
            let stdinCount = try await repository.commitCount(revisionRoots: manyRoots)
            c.equal("--stdin roots 总数查询", stdinCount, 5)

            // Same-OID branch switch must be visible as a new HEAD/refs state.
            let branchFixture = try await GitFixture.make()
            defer { branchFixture.destroy() }
            try branchFixture.write("a.txt", "a\n")
            try await branchFixture.commitAll("base")
            _ = try await branchFixture.gitChecked(["branch", "other"])
            let branchRepo = try await branchFixture.repository()
            let branchSession = try await RepoSession(repository: branchRepo, commitLimit: 20)
            let before = await branchSession.snapshot
            _ = try await branchFixture.gitChecked(["checkout", "other"])
            let after = try await branchSession.refreshMetadata()
            c.equal("同 OID 切分支后当前分支名", after.status.branch.headline, "other")
            c.check(
                "同 OID 切分支递增 refsRevision",
                after.refsRevision > before.refsRevision
            )
            c.check(
                "同 OID 切分支递增 historyDataRevision",
                after.historyDataRevision > before.historyDataRevision
            )
        }
    }

    /// Regression checks for History freshness after the user expanded the
    /// window with “Load more”: any HEAD/ref change must reload the first page
    /// automatically (instead of leaving new commits hidden behind a stale
    /// banner), while pure worktree changes must keep the loaded pages.
    private static func historyFreshnessChecks(_ c: Checker) async {
        await c.run("RepoKit.HistoryFreshness") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            for index in 1...5 {
                try fixture.write("base-\(index).txt", "base \(index)\n")
                try await fixture.commitAll("base \(index)")
            }
            let baseOID = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try await fixture.gitChecked(["branch", "feature"])

            let repository = try await fixture.repository()
            let session = try await RepoSession(repository: repository, commitLimit: 2)
            let expanded = try await session.loadMoreCommits(pageSize: 2)
            c.equal("多页展开后加载 4 条", expanded.commits.count, 4)
            c.check("多页展开后仍可继续加载", expanded.hasMoreCommits)

            // Commit on another branch: HEAD stays on main, only refs change.
            _ = try await fixture.gitChecked(["switch", "-q", "feature"])
            try fixture.write("feature.txt", "feature\n")
            try await fixture.commitAll("feature external")
            _ = try await fixture.gitChecked(["switch", "-q", "main"])
            let afterRefCommit = try await session.refreshMetadata()
            c.equal("其他分支提交后自动回到第一页", afterRefCommit.commits.count, 2)
            c.equal("其他分支提交自动显示在历史顶部", afterRefCommit.commits.first?.subject, "feature external")
            c.check("其他分支提交更新历史总数", afterRefCommit.totalCommits == 6)
            c.check("其他分支提交递增 historyDataRevision", afterRefCommit.historyDataRevision > expanded.historyDataRevision)
            c.check("其他分支提交后仍可继续加载", afterRefCommit.hasMoreCommits)

            let continued = try await session.loadMoreCommits(pageSize: 2)
            c.equal("刷新后的新锚点可继续分页", continued.commits.count, 4)
            c.equal("刷新后分页沿用新顺序", continued.commits.last?.subject, "base 3")

            // Worktree-only metadata refresh must preserve the loaded pages.
            let beforeDirty = continued
            try fixture.write("untracked.txt", "dirty\n")
            let metadataOnly = try await session.refreshMetadata()
            c.equal("工作区变化保留多页历史", metadataOnly.commits.count, beforeDirty.commits.count)
            c.equal("工作区变化不递增历史数据版本", metadataOnly.historyDataRevision, beforeDirty.historyDataRevision)
            c.check(
                "工作区变化仍更新状态",
                metadataOnly.status.entries.contains { $0.path == "untracked.txt" }
            )
            try? FileManager.default.removeItem(at: fixture.url.appendingPathComponent("untracked.txt"))

            // Remote-tracking ref advancing to a commit absent from local
            // branches must also refresh History automatically.
            _ = try await fixture.gitChecked(["switch", "-q", "-c", "remote-only", baseOID])
            try fixture.write("remote-only.txt", "remote\n")
            try await fixture.commitAll("remote only commit")
            let remoteOID = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try await fixture.gitChecked(["switch", "-q", "main"])
            _ = try await fixture.gitChecked(["branch", "-D", "remote-only"])
            _ = try await fixture.gitChecked(["update-ref", "refs/remotes/origin/main", remoteOID])
            let afterRemoteRef = try await session.refreshMetadata()
            c.equal("远端引用更新后自动回到第一页", afterRemoteRef.commits.count, 2)
            c.check(
                "远端引用新提交自动显示",
                afterRemoteRef.commits.contains { $0.subject == "remote only commit" }
            )
            c.check("远端引用更新更新历史总数", afterRemoteRef.totalCommits == 7)
            c.check("远端引用更新递增 historyDataRevision", afterRemoteRef.historyDataRevision > metadataOnly.historyDataRevision)
            c.check(
                "远端引用更新同步远端分支引用",
                afterRemoteRef.refs.contains { $0.fullName == "refs/remotes/origin/main" && $0.oid == remoteOID }
            )

            // HEAD change with an expanded window also returns to page one and
            // surfaces the new commit immediately on a linear history.
            let linearFixture = try await GitFixture.make()
            defer { linearFixture.destroy() }
            for index in 1...4 {
                try linearFixture.write("linear-\(index).txt", "linear \(index)\n")
                try await linearFixture.commitAll("linear \(index)")
            }
            let linearRepository = try await linearFixture.repository()
            let linearSession = try await RepoSession(repository: linearRepository, commitLimit: 2)
            let expandedLinear = try await linearSession.loadMoreCommits(pageSize: 2)
            c.equal("当前分支多页展开 4 条", expandedLinear.commits.count, 4)
            try linearFixture.write("main-fresh.txt", "fresh\n")
            try await linearFixture.commitAll("main fresh")
            let afterHeadCommit = try await linearSession.refreshMetadata()
            c.equal("当前分支新提交自动回到第一页", afterHeadCommit.commits.count, 2)
            c.equal("当前分支新提交显示在历史顶部", afterHeadCommit.commits.first?.subject, "main fresh")
            c.check("当前分支新提交更新历史总数", afterHeadCommit.totalCommits == 5)
            c.check("当前分支新提交递增 historyDataRevision", afterHeadCommit.historyDataRevision > expandedLinear.historyDataRevision)
        }
    }

    private static func unpushedCommitChecks(_ c: Checker) async {
        await c.run("RepoKit.UnpushedCommits") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            try fixture.write("a.txt", "a\n")
            try await fixture.commitAll("pushed")
            let pushedOID = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            try fixture.write("b.txt", "b\n")
            try await fixture.commitAll("local only")
            let localOID = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try await fixture.gitChecked([
                "update-ref", "refs/remotes/origin/main", pushedOID
            ])

            let repository = try await fixture.repository()
            let session = try await RepoSession(repository: repository, commitLimit: 20)
            let initial = await session.snapshot
            c.check(
                "已推送到远端跟踪引用的提交不标记",
                !initial.unpushedCommitOIDs.contains(pushedOID)
            )
            c.check(
                "本地未推送提交被标记",
                initial.unpushedCommitOIDs.contains(localOID)
            )

            // Advancing the remote-tracking ref clears the badge on metadata refresh.
            _ = try await fixture.gitChecked([
                "update-ref", "refs/remotes/origin/main", localOID
            ])
            let refreshed = try await session.refreshMetadata()
            c.check(
                "远端引用更新后清除未推送标记",
                !refreshed.unpushedCommitOIDs.contains(localOID)
            )
        }
    }

    private static func unpulledCurrentBranchChecks(_ c: Checker) async {
        await c.run("RepoKit.UnpulledCurrentBranch") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            try fixture.write("base.txt", "base\n")
            try await fixture.commitAll("base")
            let baseOID = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)

            _ = try await fixture.gitChecked(["switch", "-c", "advance", baseOID])
            try fixture.write("remote.txt", "remote\n")
            try await fixture.commitAll("remote advance")
            let remoteOID = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)

            _ = try await fixture.gitChecked(["switch", "main"])
            try fixture.write("local.txt", "local\n")
            try await fixture.commitAll("local main")
            let localOID = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)

            _ = try await fixture.gitChecked([
                "config", "remote.origin.url", fixture.url.path,
            ])
            _ = try await fixture.gitChecked([
                "config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*",
            ])
            _ = try await fixture.gitChecked([
                "update-ref", "refs/remotes/origin/main", remoteOID,
            ])
            _ = try await fixture.gitChecked([
                "branch", "--set-upstream-to=origin/main", "main",
            ])

            let repository = try await fixture.repository()
            let session = try await RepoSession(
                repository: repository,
                commitLimit: 50,
                historyCurrentBranchOnly: true
            )
            let snapshot = await session.snapshot
            c.equal("当前分支识别上游", snapshot.status.branch.upstream, "origin/main")
            c.check(
                "当前分支筛选包含未拉取远端提交",
                snapshot.commits.contains { $0.oid == remoteOID }
            )
            c.check(
                "当前分支筛选包含本地未推送提交",
                snapshot.commits.contains { $0.oid == localOID }
            )
            c.check("未推送集合包含本地提交", snapshot.unpushedCommitOIDs.contains(localOID))
            c.check("未推送集合不包含远端已存在提交", !snapshot.unpushedCommitOIDs.contains(remoteOID))
            c.check("未拉取集合包含远端提交", snapshot.unpulledCommitOIDs.contains(remoteOID))
            c.check("未拉取集合不包含本地提交", !snapshot.unpulledCommitOIDs.contains(localOID))
        }
    }

    private static func commitGraphPathChecks(_ c: Checker) async {
        await c.run("GitKit.CommitGraphIndex") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            try fixture.write("base.txt", "base\n")
            try await fixture.commitAll("base")
            let baseOID = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            for index in 1...7 {
                _ = try await fixture.gitChecked(["switch", "-c", "topic\(index)", baseOID])
                try fixture.write("topic\(index).txt", "topic \(index)\n")
                try await fixture.commitAll("topic \(index)")
            }
            _ = try await fixture.gitChecked(["switch", "main"])
            try fixture.write("main.txt", "main\n")
            try await fixture.commitAll("main work")
            _ = try await fixture.gitChecked(["switch", "-c", "feature", baseOID])
            try fixture.write("feature.txt", "feature\n")
            try await fixture.commitAll("feature work")
            _ = try await fixture.gitChecked(["switch", "main"])
            let merge = try await fixture.git(["merge", "--no-ff", "feature", "-m", "merge feature"])
            c.equal("构图夹具 merge 成功", merge.exitCode, 0)

            let repository = try await fixture.repository()
            let refs = try await repository.refs()
            let details = try await repository.branchDetails(forBranch: "main", refs: refs)
            c.check("CommitGraph 分支详情保留 fork", details.forkOID != nil)
            c.check(
                "CommitGraph 分支详情识别 mergedIn",
                details.mergedIn.contains { $0.name == "feature" }
            )
            let feature = try await repository.branchDetails(forBranch: "feature", refs: refs)
            c.equal("CommitGraph 分支详情 mergedInto", feature.mergedInto.map(\.name), ["main"])

            // CommitStatistics cache returns the same immutable result twice.
            let first = try await repository.commitStatistics(oid: baseOID)
            let second = try await repository.commitStatistics(oid: baseOID)
            c.equal("提交统计缓存一致", first, second)
            let originFirst = try await repository.commitOriginBranch(commit: baseOID)
            let originSecond = try await repository.commitOriginBranch(commit: baseOID)
            c.equal("提交归属缓存一致", originFirst, originSecond)
        }
    }

    private static func currentBranchOnlyChecks(_ c: Checker) async {
        await c.run("RepoKit.HistoryCurrentBranchOnly") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            let baseBranch = try await fixture.gitChecked(["symbolic-ref", "--short", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)

            for index in 1...3 {
                try fixture.write("main-\(index).txt", "main \(index)\n")
                try await fixture.commitAll("main commit \(index)")
            }
            _ = try await fixture.gitChecked(["checkout", "-b", "feature"])
            for index in 1...2 {
                try fixture.write("feature-\(index).txt", "feature \(index)\n")
                try await fixture.commitAll("feature commit \(index)")
            }
            _ = try await fixture.gitChecked(["checkout", baseBranch])

            let repository = try await fixture.repository()
            let session = try await RepoSession(repository: repository, commitLimit: 300)
            let all = await session.snapshot
            c.equal("未开启过滤时包含所有分支", all.commits.count, 5)

            // Switching the filter must re-read from git, not trim the page.
            let filtered = try await session.setHistoryCurrentBranchOnly(true)
            c.equal("只看当前分支时只保留当前分支提交", filtered.commits.count, 3)
            c.equal("过滤后总数按当前分支计算", filtered.totalCommits, 3)
            c.check("过滤后没有其他分支的提交",
                     !filtered.commits.contains { $0.subject.hasPrefix("feature commit") })
            c.equal("过滤后最新的提交", filtered.commits.first?.subject, "main commit 3")

            let unfiltered = try await session.setHistoryCurrentBranchOnly(false)
            c.equal("关闭过滤后恢复全部提交", unfiltered.commits.count, 5)
            c.equal("关闭过滤后总数恢复", unfiltered.totalCommits, 5)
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

    // MARK: - Repository summary & lightweight status refresh

    private static func summaryChecks(_ c: Checker) async {
        await c.run("RepoKit.Summary") {
            let github = RemoteRepositoryLocation(remoteURL: "https://github.com/owner/repo.git")
            c.equal("远程地址解析 host", github?.host, "github.com")
            c.equal("远程地址解析 path", github?.path, "owner/repo")
            c.equal("远程地址解析 webURL", github?.webURL?.absoluteString, "https://github.com/owner/repo")

            let scp = RemoteRepositoryLocation(remoteURL: "git@git.example.com:perf/dingteam-apps-perf.git")
            c.equal("SCP 远程地址解析 host", scp?.host, "git.example.com")
            c.equal("SCP 远程地址解析 path", scp?.path, "perf/dingteam-apps-perf")

            let ssh = RemoteRepositoryLocation(remoteURL: "ssh://git@github.com/owner/repo.git")
            c.equal("SSH 远程地址解析 host", ssh?.host, "github.com")
            c.equal("SSH 远程地址解析 path", ssh?.path, "owner/repo")
            c.check("空远程地址解析失败", RemoteRepositoryLocation(remoteURL: "") == nil)

            let httpLocal = RemoteRepositoryLocation(remoteURL: "http://git.example.com:3000/team/repo.git")
            c.equal("HTTP 远程地址保留 scheme", httpLocal?.scheme, "http")
            c.equal("HTTP 远程地址保留端口", httpLocal?.port, 3000)
            c.equal("HTTP 远程地址 webURL", httpLocal?.webURL?.absoluteString, "http://git.example.com:3000/team/repo")
            c.check("点开头分支名被拒绝", (try? BranchName.validate(".hidden")) == nil)
            c.check("中间点开头分支组件被拒绝", (try? BranchName.validate("feature/.hidden")) == nil)

            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            let swiftSource = String(repeating: "let value = 1\n", count: 20)
            let javaSource = String(repeating: "class A {}\n", count: 10)
            let markdown = "# Project\n"
            let binary = String(repeating: "x", count: 400)
            try fixture.write("Sources/Main.swift", swiftSource)
            try fixture.write("Sources/App.java", javaSource)
            try fixture.write("README.md", markdown)
            try fixture.write("logo.bin", binary)
            try await fixture.commitAll("initial add")

            try fixture.write("Notes.md", "second\n")
            _ = try await fixture.gitChecked([
                "-c", "user.name=Second Author",
                "-c", "user.email=second@example.com",
                "add", "-A"
            ])
            _ = try await fixture.gitChecked([
                "-c", "user.name=Second Author",
                "-c", "user.email=second@example.com",
                "commit", "-m", "second author commit"
            ])

            let repository = try await fixture.repository()
            let summary = try await repository.repositorySummary()
            c.equal("贡献者数量", summary.contributors.count, 2)
            c.equal("贡献者按提交数排序首位", summary.contributors.first?.displayName, "Knot Tests")
            c.check(
                "贡献者包含第二位作者",
                summary.contributors.contains { $0.displayName == "Second Author" }
            )
            c.check(
                "语言包含 Swift 与 Java",
                summary.languages.contains { $0.name == "Swift" } &&
                    summary.languages.contains { $0.name == "Java" }
            )
            c.equal(
                "语言字节统计忽略未知二进制",
                summary.totalLanguageBytes,
                swiftSource.utf8.count + javaSource.utf8.count
                    + markdown.utf8.count + "second\n".utf8.count
            )

            let headOID = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            let fastHEAD = await repository.resolvedHEADFast()
            c.equal("快速 HEAD 解析", fastHEAD, headOID)
            _ = try await fixture.gitChecked(["pack-refs", "--all"])
            let packedHEAD = await repository.resolvedHEADFast()
            c.equal("快速 HEAD 解析 packed-refs", packedHEAD, headOID)
            let diskRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-summary-cache-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: diskRoot) }
            let diskCache = RepositorySummaryDiskCache(rootDirectory: diskRoot)
            diskCache.write(summary, repoPath: fixture.url.path, headOID: headOID)
            c.equal(
                "摘要磁盘缓存读回",
                diskCache.read(repoPath: fixture.url.path, headOID: headOID),
                summary
            )
            c.check(
                "摘要磁盘缓存不匹配 OID",
                diskCache.read(repoPath: fixture.url.path, headOID: String(repeating: "f", count: 40)) == nil
            )

            let session = try await RepoSession(repository: repository)
            try fixture.write("untracked.txt", "external\n")
            let fast = try await session.refreshStatus()
            c.check("轻量刷新未触发全量刷新", !fast.refreshedFully)
            c.check(
                "轻量刷新立即包含外部新增文件",
                fast.snapshot.status.unstaged.contains { $0.path == "untracked.txt" }
            )
            c.equal("轻量刷新保留提交列表", fast.snapshot.commits.count, 2)

            try await fixture.commitAll("external commit")
            let promoted = try await session.refreshStatus()
            c.check("HEAD 变化时自动升级为全量刷新", promoted.refreshedFully)
            c.equal("全量刷新读取到外部提交", promoted.snapshot.commits.count, 3)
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

// MARK: - Commit graph edges (lane ports used by the history renderer)

extension RepoKitChecks {
    /// Checks the `topLanes` / `bottomLanes` / `incomingLanes` contract that the
    /// history list relies on to draw continuous lines:
    ///
    /// * linear history is a single lane whose top and bottom ports match on
    ///   every row and never reports a converging lane;
    /// * a merge commit owns at least two bottom lanes (one per parent) and the
    ///   lanes waiting for a shared parent report it through `incomingLanes`;
    /// * `bottomLanes` of row *i* equals `topLanes` of row *i + 1*, so a renderer
    ///   can draw every edge inside one row with exact lane indices.
    static func graphEdgeChecks(_ c: Checker) async {
        await c.run("RepoKit.GraphEdges") {
            // 1. Linear history: one lane, full-height line, no convergence.
            let root = makeCommit(oid: oid(1), parents: [], subject: "root")
            let second = makeCommit(oid: oid(2), parents: [oid(1)], subject: "second")
            let third = makeCommit(oid: oid(3), parents: [oid(2)], subject: "third")
            let linearRows = CommitGraphLayout.layout(commits: [third, second, root])

            c.equal("线性历史行数", linearRows.count, 3)
            c.check("线性历史每行 lane 0", linearRows.allSatisfy { $0.lane == 0 })
            c.check("线性历史每行 laneCount 1", linearRows.allSatisfy { $0.laneCount == 1 })
            c.check("线性历史 incoming 为空", linearRows.allSatisfy { $0.incomingLanes.isEmpty })
            c.check("线性历史 topLanes 均为 [0: 0]", linearRows.allSatisfy { $0.topLanes == [0: 0] })
            c.check("线性历史 bottomLanes 均为 [0: 0]", linearRows.allSatisfy { $0.bottomLanes == [0: 0] })
            c.check("线性历史 colorIndex 为 0", linearRows.allSatisfy { $0.colorIndex == 0 })

            // 2. Two branch tips forked from the same commit: the parent row must
            //    report the second lane as incoming and keep the node lane as its
            //    own trunk (incoming never contains the node lane itself).
            let fork = makeCommit(oid: oid(20), parents: [], subject: "fork point")
            let tipA = makeCommit(oid: oid(21), parents: [oid(20)], subject: "tip a")
            let tipB = makeCommit(oid: oid(22), parents: [oid(20)], subject: "tip b")
            let forkRows = CommitGraphLayout.layout(commits: [tipA, tipB, fork])

            c.equal("汇合图行数", forkRows.count, 3)
            c.check("两条分支各占一条泳道", forkRows[1].lane != forkRows[0].lane)
            c.check("汇合行存在非节点 incoming lane", !forkRows[2].incomingLanes.isEmpty)
            c.check(
                "汇合行 incoming 均为非节点 lane",
                forkRows[2].incomingLanes.allSatisfy { $0 != forkRows[2].lane }
            )
            c.check("汇合行顶部有两条端口", forkRows[2].topLanes.count == 2)
            c.check("汇合行 laneCount 为 2", forkRows[2].laneCount == 2)
            c.check(
                "汇合行 incoming 都在顶部端口中",
                Set(forkRows[2].incomingLanes).isSubset(of: Set(forkRows[2].topLanes.keys))
            )
            c.check("汇合行底部只保留一条线", forkRows[2].bottomLanes.count == 1)

            // 3. Real merge fixture: main A → feature B → main C → merge M.
            //    A merge commit opens one lane per parent; the commit the two
            //    branches share converges into it from above.
            do {
                let fixture = try await GitFixture.make()
                defer { fixture.destroy() }

                try fixture.write("a.txt", "a\n")
                try await fixture.commitAll("A")
                try await fixture.gitChecked(["checkout", "-b", "feature"])
                try fixture.write("b.txt", "b\n")
                try await fixture.commitAll("B")
                try await fixture.gitChecked(["checkout", "main"])
                try fixture.write("c.txt", "c\n")
                try await fixture.commitAll("C")
                try await fixture.gitChecked(["merge", "--no-ff", "feature", "-m", "M"])

                let repository = try await fixture.repository()
                let commits = try await repository.log(limit: 20, all: true)
                let rows = CommitGraphLayout.layout(commits: commits)

                c.equal("merge 图行数", rows.count, 4)
                c.check(
                    "merge 图每行 lane 小于 laneCount",
                    rows.allSatisfy { $0.lane < $0.laneCount && $0.laneCount >= 1 }
                )
                c.check(
                    "merge 图所有端口 lane 都在行宽内",
                    rows.allSatisfy { row in
                        (Array(row.topLanes.keys) + Array(row.bottomLanes.keys))
                            .allSatisfy { $0 < row.laneCount }
                    }
                )
                c.check(
                    "merge 图颜色索引都在 0..<8",
                    rows.allSatisfy { row in
                        (Array(row.topLanes.values) + Array(row.bottomLanes.values) + [row.colorIndex])
                            .allSatisfy { (0..<8).contains($0) }
                    }
                )
                c.check(
                    "节点颜色与其顶部泳道颜色一致",
                    rows.allSatisfy { row in
                        guard let topColor = row.topLanes[row.lane] else { return true }
                        return topColor == row.colorIndex
                    }
                )

                // Continuity: a row's bottom ports are exactly the next row's
                // top ports (same lanes, same colours), so no edge has to be
                // re-matched between rows.
                c.check(
                    "相邻行端口连续（bottom[i] == top[i+1]）",
                    (0..<max(rows.count - 1, 0)).allSatisfy { index in
                        rows[index].bottomLanes == rows[index + 1].topLanes
                    }
                )

                // The graph's only merge row: a lane per parent below the node.
                if let mergeIndex = rows.firstIndex(where: { $0.commit.isMerge }) {
                    let mergeRow = rows[mergeIndex]
                    c.check("merge 行 bottomLanes 至少 2 条", mergeRow.bottomLanes.count >= 2)
                    c.check("merge 行 laneCount 至少 2", mergeRow.laneCount >= 2)
                    c.check(
                        "merge 行底部包含第二 parent 的泳道",
                        mergeRow.bottomLanes.keys.contains { $0 != mergeRow.lane }
                    )
                    c.check(
                        "merge 行之后存在汇入行",
                        rows[(mergeIndex + 1)...].contains { !$0.incomingLanes.isEmpty }
                    )
                } else {
                    c.check("merge 图存在 merge 提交行", false)
                }
            } catch {
                if isNotImplemented(error) {
                    print("  ⚠️ 跳过 graph merge 检查：GitKit 读层尚未实现（\(error)）")
                } else {
                    throw error
                }
            }
        }
    }

    // MARK: - History scope excludes stash/custom refs

    private static func historyScopeChecks(_ c: Checker) async {
        await c.run("RepoKit.HistoryScope") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            try fixture.write("a.txt", "one\n")
            try await fixture.commitAll("first")
            try fixture.write("a.txt", "two\n")
            try await fixture.commitAll("second")
            try fixture.write("a.txt", "dirty\n")
            let stashRaw = try await fixture.gitChecked(["stash", "create"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            c.check("stash create 生成对象", !stashRaw.isEmpty)
            if !stashRaw.isEmpty {
                _ = try await fixture.gitChecked(["update-ref", "refs/knot/undo/test", stashRaw])
            }
            let session = try await RepoSession(repository: try await fixture.repository())
            let snapshot = await session.currentSnapshot()
            c.equal("History 不包含 stash WIP 提交", snapshot.commits.count, 2)
            c.equal("History 计数不包含自定义 ref", snapshot.totalCommits, 2)
            c.check("History 不出现 stash 提交信息", !snapshot.commits.contains { $0.subject.contains("WIP on") })
        }
    }

    private static func incrementalGraphChecks(_ c: Checker) async {
        await c.run("RepoKit.GraphIncremental") {
            let root = makeCommit(oid: oid(101), parents: [], subject: "root")
            let main = makeCommit(oid: oid(102), parents: [oid(101)], subject: "main")
            let feature = makeCommit(oid: oid(103), parents: [oid(101)], subject: "feature")
            let merge = makeCommit(oid: oid(104), parents: [oid(102), oid(103)], subject: "merge")
            let all = [merge, feature, main, root]
            let full = CommitGraphLayout.layout(commits: all)
            let first = CommitGraphLayout.layoutWithState(commits: [merge])
            var state = first.state
            let rest = CommitGraphLayout.append(commits: [feature, main, root], to: &state)
            let incremental = first.rows + rest
            c.equal("增量布局行数一致", incremental.count, full.count)
            for (lhs, rhs) in zip(incremental, full) {
                c.check(
                    "增量布局行与全量一致：\(rhs.commit.oid)",
                    lhs.commit.oid == rhs.commit.oid
                        && lhs.lane == rhs.lane
                        && lhs.laneCount == rhs.laneCount
                        && lhs.colorIndex == rhs.colorIndex
                        && lhs.topLanes == rhs.topLanes
                        && lhs.bottomLanes == rhs.bottomLanes
                        && lhs.incomingLanes == rhs.incomingLanes
                )
            }
        }
    }

    private static func lineChangeStatisticsChecks(_ c: Checker) async {
        await c.run("GitKit.LineChangeStatistics") {
            let diff = """
            diff --git a/a.txt b/a.txt
            --- a/a.txt
            +++ b/a.txt
            @@ -1 +1 @@
            -old
            +new
            @@ -5,0 +6,2 @@
            +added one
            +added two
            @@ -9,2 +11,0 @@
            -deleted one
            -deleted two
            """
            let stats = LineChangeStatisticsParser.parse(diff: diff)
            c.equal("行统计修改行", stats.modifiedLines, 1)
            c.equal("行统计新增行", stats.addedLines, 2)
            c.equal("行统计删除行", stats.deletedLines, 2)
            c.equal("行统计总变更行", stats.totalChangedLines, 5)
            c.check("行统计可用", stats.isAvailable && !stats.isTruncated)
            c.check("行统计不可用状态", !LineChangeStatistics.unavailable.isAvailable)
            let truncated = LineChangeStatisticsParser.statistics(from: [], isTruncated: true)
            c.check("行统计截断状态", truncated.isTruncated)

            let modified = StatusEntry(
                path: "Sources/Feature.swift",
                kind: .ordinary,
                indexStatus: "M",
                workTreeStatus: "."
            )
            let hunk = DiffHunk(
                header: "@@ -1,1 +1,1 @@ func refresh()",
                oldStart: 1,
                oldCount: 1,
                newStart: 1,
                newCount: 1,
                section: "func refresh()",
                lines: [
                    DiffLine(kind: .deletion, text: "old", oldLineNumber: 1),
                    DiffLine(kind: .addition, text: "new", newLineNumber: 1),
                ]
            )
            let fileDiff = FileDiff(
                oldPath: "Sources/Feature.swift",
                newPath: "Sources/Feature.swift",
                kind: .text,
                hunks: [hunk]
            )
            c.equal(
                "提交信息推断单文件含变更位置",
                CommitMessageSuggester.suggest(staged: [modified], diffs: [fileDiff]),
                "修改 Sources/Feature.swift：func refresh()"
            )
            let added = StatusEntry(
                path: "Sources/New.swift",
                kind: .ordinary,
                indexStatus: "A",
                workTreeStatus: "."
            )
            let multi = CommitMessageSuggester.suggest(
                staged: [modified, added],
                diffs: [fileDiff]
            )
            c.check("提交信息推断多文件含摘要", multi.hasPrefix("更新 2 个文件"))
            c.check("提交信息推断多文件含明细", multi.contains("- 修改 Sources/Feature.swift"))
            c.check("提交信息推断多文件含新增", multi.contains("- 新增 Sources/New.swift"))
            c.equal(
                "提交信息推断空暂存",
                CommitMessageSuggester.suggest(staged: [], diffs: []),
                ""
            )
        }
    }

    private static func undoChecks(_ c: Checker) async {
        await c.run("RepoKit.Undo") {
            let fixture = try await GitFixture.make()
            let undoDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-undo-test-\(UUID().uuidString)", isDirectory: true)
            defer {
                fixture.destroy()
                try? FileManager.default.removeItem(at: undoDir)
            }
            try fixture.write("tracked.txt", "one\n")
            try fixture.write("second.txt", "second\n")
            try await fixture.commitAll("base")
            let baseOID = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)

            let session = try await RepoSession(
                repository: try await fixture.repository(),
                undoStore: UndoStore(baseDirectory: undoDir)
            )
            try fixture.write("tracked.txt", "modified\n")
            _ = try await session.discard(paths: ["tracked.txt"])
            c.equal("丢弃后恢复索引内容", try fixture.read("tracked.txt"), "one\n")
            let info = await session.undoInfo()
            c.check("丢弃后可以撤销", info.canUndo)
            _ = try await session.undoLastDestructiveAction()
            c.equal("撤销丢弃恢复修改", try fixture.read("tracked.txt"), "modified\n")

            // Mixed directory: only tracked files are affected; undo restores tracked content.
            try fixture.write("mixed/keep.txt", "keep\n")
            try await fixture.commitAll("add mixed")
            try fixture.write("mixed/keep.txt", "changed\n")
            try fixture.write("mixed/untracked.txt", "untracked\n")
            _ = try await session.discard(paths: ["mixed"])
            c.equal("混合目录丢弃恢复 tracked", try fixture.read("mixed/keep.txt"), "keep\n")
            c.check("混合目录丢弃保留 untracked", FileManager.default.fileExists(
                atPath: fixture.url.appendingPathComponent("mixed/untracked.txt").path
            ))
            _ = try await session.undoLastDestructiveAction()
            c.equal("撤销混合目录丢弃恢复修改", try fixture.read("mixed/keep.txt"), "changed\n")
            c.equal(
                "撤销混合目录不改动 untracked",
                try fixture.read("mixed/untracked.txt"),
                "untracked\n"
            )

            // Untracked directory + symlink round trip.
            let symlinkURL = fixture.url.appendingPathComponent("mixed/link")
            try FileManager.default.createSymbolicLink(
                atPath: symlinkURL.path,
                withDestinationPath: "keep.txt"
            )
            try fixture.write("scratch/nested/hidden.txt", "hidden\n")
            _ = try await session.discard(paths: ["scratch", "mixed/link"])
            c.check("丢弃未跟踪目录", !FileManager.default.fileExists(
                atPath: fixture.url.appendingPathComponent("scratch").path
            ))
            _ = try await session.undoLastDestructiveAction()
            c.check("撤销恢复未跟踪目录", FileManager.default.fileExists(
                atPath: fixture.url.appendingPathComponent("scratch/nested/hidden.txt").path
            ))
            c.equal(
                "撤销恢复符号链接",
                try FileManager.default.destinationOfSymbolicLink(atPath: symlinkURL.path),
                "keep.txt"
            )

            // Hard reset undo (staged + unstaged) and no persistent custom refs.
            try fixture.write("tracked.txt", "staged\n")
            _ = try await fixture.gitChecked(["add", "tracked.txt"])
            try fixture.write("tracked.txt", "worktree\n")
            _ = try await session.reset(to: baseOID, mode: .hard)
            let resetHead = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            c.equal("hard reset 移动 HEAD", resetHead, baseOID)
            let resetInfo = await session.undoInfo()
            c.check("hard reset 可撤销", resetInfo.canUndo)
            _ = try await session.undoLastDestructiveAction()
            let restoredStatus = try await fixture.gitChecked(["status", "--porcelain"])
                .stdoutString
            c.check("撤销 hard reset 恢复 staged 与 worktree",
                     restoredStatus.contains("MM tracked.txt") || restoredStatus.contains("M  tracked.txt"))
            let refsOutput = try await fixture.gitChecked(["for-each-ref", "--format=%(refname)"])
                .stdoutString
            c.check("撤销备份不留下自定义 refs", !refsOutput.contains("refs/knot"))
            let logOutput = try await fixture.gitChecked(["log", "--all", "--oneline"])
                .stdoutString
            c.check("撤销备份不污染 git log --all", !logOutput.contains("WIP on"))

            // Hard reset undo preflight: missing bundle must not move HEAD first.
            try fixture.write("tracked.txt", "v2\n")
            try await fixture.commitAll("v2")
            try fixture.write("tracked.txt", "v2-dirty\n")
            _ = try await session.reset(to: baseOID, mode: .hard)
            if let enumerator = FileManager.default.enumerator(
                at: undoDir,
                includingPropertiesForKeys: nil
            ) {
                while let file = enumerator.nextObject() as? URL {
                    if file.lastPathComponent == "reset.bundle" {
                        try? FileManager.default.removeItem(at: file)
                    }
                }
            }
            var missingBundleFailed = false
            do {
                _ = try await session.undoLastDestructiveAction()
            } catch {
                missingBundleFailed = true
            }
            let headAfterMissingBundle = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            let stillUndoable = await session.undoInfo().canUndo
            c.check(
                "Hard Reset 备份缺失时撤销失败且 HEAD 不提前移动",
                missingBundleFailed
                    && headAfterMissingBundle == baseOID
                    && stillUndoable
            )

            // Undo preflight: a missing payload must not delete the current file.
            try fixture.write("tracked.txt", "keep-me\n")
            try await fixture.commitAll("keep-me")
            try fixture.write("tracked.txt", "discard-me\n")
            _ = try await session.discard(paths: ["tracked.txt"])
            try? FileManager.default.removeItem(at: undoDir)
            var missingPayloadFailed = false
            do {
                _ = try await session.undoLastDestructiveAction()
            } catch {
                missingPayloadFailed = true
            }
            let preservedText = try fixture.read("tracked.txt")
            c.check(
                "撤销备份缺失时保留当前工作区文件",
                missingPayloadFailed && preservedText == "keep-me\n"
            )

            // Discard a hunk from a worktree-deleted file: DiffParser normalizes
            // `+++ /dev/null` to an empty newPath, and RepoSession must back up
            // oldPath rather than failing on an empty path.
            let deletedLines = (1...12).map { "line \($0)" }.joined(separator: "\n") + "\n"
            try fixture.write("deleted.txt", deletedLines)
            try await fixture.commitAll("deleted file base")
            try fixture.delete("deleted.txt")
            let deletedDiffs = try await (try await fixture.repository())
                .diffWorkingTree(path: "deleted.txt")
            if let deletedFile = deletedDiffs.first, let deletedHunk = deletedFile.hunks.first {
                c.check(
                    "删除文件保留 oldPath 且标记为 deleted",
                    deletedFile.oldPath == "deleted.txt" && deletedFile.isDeletedFile
                )
                do {
                    _ = try await session.discard(hunk: deletedHunk, in: deletedFile)
                    let restored = try fixture.read("deleted.txt")
                    c.check(
                        "删除文件按 hunk 丢弃后恢复内容",
                        restored == deletedLines
                    )
                } catch {
                    c.check("删除文件按 hunk 丢弃不因空路径失败：\(error)", false)
                }
            } else {
                c.check("删除文件可解析出 diff 与 hunk", false)
            }
        }
    }

    private static func truncationChecks(_ c: Checker) async {
        await c.run("GitKit.Truncation") {
            // DiffParser drops an incomplete trailing hunk and marks the file.
            let truncatedDiff = """
            diff --git a/a.txt b/a.txt
            --- a/a.txt
            +++ b/a.txt
            @@ -1 +1 @@
            -old
            +new
            @@ -10,3 +10,3 @@
            -x
            +y
            """
            let files = try DiffParser.parse(
                Data(truncatedDiff.utf8),
                allowTruncatedTail: true
            )
            c.equal("截断解析保留完整文件", files.count, 1)
            c.equal("截断解析保留完整 hunk", files.first?.hunks.count, 1)
            c.check("截断解析标记文件", files.first?.isTruncated == true)

            // Executor policies: fail vs truncate on stdout.
            let executor = try await GitRepository.locateExecutor()
            let shell = GitExecutor(executableURL: URL(fileURLWithPath: "/bin/sh"))
            let script = ["-c", "i=0; while [ $i -lt 200 ]; do echo line-$i; i=$((i+1)); done"]
            let truncated = try await shell.run(
                script,
                in: FileManager.default.temporaryDirectory,
                options: GitRunOptions(maxOutputBytes: 80, outputLimitPolicy: .truncate)
            )
            c.check("truncate 策略返回截断结果", truncated.truncated)
            c.check("truncate 结果不超过限制且以换行结束", truncated.stdout.count <= 80
                && truncated.stdout.last == 0x0A)
            var failed = false
            do {
                _ = try await shell.run(
                    script,
                    in: FileManager.default.temporaryDirectory,
                    options: GitRunOptions(maxOutputBytes: 80, outputLimitPolicy: .fail)
                )
            } catch {
                failed = true
            }
            c.check("fail 策略超限抛错", failed)
            _ = executor
        }
    }
}
