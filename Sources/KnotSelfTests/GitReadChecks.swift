import Foundation
import GitKit

/// Read-layer checks: status/log/refs/remotes/stashes/operation state/diffs.
/// Every scenario builds a throwaway repository through `GitFixture`.
public enum GitReadChecks {
    public static func run(_ c: Checker) async {
        await parsers(c)
        await status(c)
        await log(c)
        await refs(c)
        await tagDetails(c)
        await remotes(c)
        await stashes(c)
        await operationState(c)
        await diffWorkingTree(c)
        await diffUntracked(c)
        await diffCommit(c)
        await commitDetail(c)
        await fileContent(c)
    }

    // MARK: - Pure parsers

    private static func parsers(_ c: Checker) async {
        await c.run("GitRead parsers") {
            c.check("空 status 返回空快照", try StatusParser.parse(Data()).isClean)
            c.equal("空 log", try LogParser.parse(Data()).count, 0)
            c.equal("空 diff", try DiffParser.parse(Data()).count, 0)

            // Large deletion diffs used to copy the hunk's line array on every
            // line (copy-on-write struct builders), turning 30k lines into
            // quadratic parsing time. Keep this as a regression guard.
            var largeDiffLines = [
                "diff --git a/large.json b/large.json",
                "deleted file mode 100644",
                "--- a/large.json",
                "+++ /dev/null",
                "@@ -1,30000 +0,0 @@",
            ]
            largeDiffLines.append(contentsOf: (1...30000).map { "-\($0)" })
            let largeStart = Date()
            let largeDiffs = try DiffParser.parse(
                Data((largeDiffLines.joined(separator: "\n") + "\n").utf8)
            )
            let largeElapsed = Date().timeIntervalSince(largeStart)
            c.check(
                "大 Diff 线性解析",
                largeDiffs.first?.removals == 30000 && largeElapsed < 2.0
            )
            c.equal("空 refs", try RefParser.parse(Data()).count, 0)

            // `%(upstream:track)` supplies per-branch ahead/behind counts.
            let trackOID = String(repeating: "c", count: 40)
            let trackedLine = [
                "refs/heads/feature",
                trackOID,
                "commit",
                "origin/feature",
                " ",
                "feature work",
                "[ahead 2, behind 3]",
            ].joined(separator: "\0") + "\n"
            let tracked = try RefParser.parse(Data(trackedLine.utf8)).first
            c.equal("refs ahead", tracked?.ahead, 2)
            c.equal("refs behind", tracked?.behind, 3)
            c.check("refs upstream", tracked?.upstream == "origin/feature")

            let goneLine = [
                "refs/heads/gone",
                trackOID,
                "commit",
                "origin/gone",
                " ",
                "gone work",
                "[gone]",
            ].joined(separator: "\0") + "\n"
            let gone = try RefParser.parse(Data(goneLine.utf8)).first
            c.equal("gone upstream ahead 为 0", gone?.ahead, 0)
            c.equal("gone upstream behind 为 0", gone?.behind, 0)
            c.equal("空 remotes", try RemoteParser.parse(Data()).count, 0)
            c.equal("空 stashes", try StashParser.parse(Data()).count, 0)

            // `git status --porcelain=v2 -z` shape, handcrafted so the checks do
            // not depend on the git version.
            let oid = String(repeating: "a", count: 40)
            let statusRecords = [
                "# branch.oid \(oid)",
                "# branch.head main",
                "# branch.upstream origin/main",
                "# branch.ab +2 -1",
                "# stash 2",
                "1 .M N... 100644 100644 100644 1111111 2222222 path with space.txt",
                "2 R. N... 100644 100644 100644 1111111 2222222 R100 new name.txt",
                "old name.txt",
                "? untracked file.txt",
            ]
            let statusData = Data((statusRecords.joined(separator: "\0") + "\0").utf8)
            let parsedStatus = try StatusParser.parse(statusData)
            c.check("branch headline", parsedStatus.branch.headline == "main")
            c.check("branch oid", parsedStatus.branch.oid == oid)
            c.check("branch upstream", parsedStatus.branch.upstream == "origin/main")
            c.equal("branch ahead", parsedStatus.branch.ahead, 2)
            c.equal("branch behind", parsedStatus.branch.behind, 1)
            c.equal("status stash header", parsedStatus.stashCount, 2)
            c.equal("status 条目数", parsedStatus.entries.count, 3)
            let spaced = parsedStatus.entries.first { $0.path == "path with space.txt" }
            c.check("带空格路径", spaced != nil)
            c.check("带空格路径 workTreeStatus", spaced?.workTreeStatus == "M")
            c.check("带空格路径 indexStatus", spaced?.indexStatus == ".")
            let renameEntry = parsedStatus.entries.first { $0.kind == .renamed }
            c.check("rename path", renameEntry?.path == "new name.txt")
            c.check("rename originalPath", renameEntry?.originalPath == "old name.txt")
            let untrackedEntry = parsedStatus.entries.first { $0.kind == .untracked }
            c.check("untracked path", untrackedEntry?.path == "untracked file.txt")

            // Unified diff with two files, a rename and a quoted/octal path.
            let rawDiff = [
                "diff --git a/alpha.txt b/alpha.txt",
                "index 1111111..2222222 100644",
                "--- a/alpha.txt",
                "+++ b/alpha.txt",
                "@@ -1,2 +1,2 @@",
                " keep",
                "-old",
                "+new",
                "diff --git a/old name.txt b/new name.txt",
                "similarity index 100%",
                "rename from old name.txt",
                "rename to new name.txt",
                "diff --git \"a/uni-\\346\\226\\207.txt\" \"b/uni-\\346\\226\\207.txt\"",
                "--- \"a/uni-\\346\\226\\207.txt\"",
                "+++ \"b/uni-\\346\\226\\207.txt\"",
                "@@ -1 +1 @@",
                "-a",
                "+b",
                "",
            ].joined(separator: "\n")
            let parsedDiffs = try DiffParser.parse(Data(rawDiff.utf8))
            c.equal("diff 文件数", parsedDiffs.count, 3)
            let alpha = parsedDiffs.first { $0.newPath == "alpha.txt" }
            c.check("alpha 单 hunk", alpha?.hunks.count == 1)
            c.check("alpha additions", alpha?.additions == 1)
            c.check("alpha removals", alpha?.removals == 1)
            c.check("context 行号", alpha?.hunks.first?.lines.first?.oldLineNumber == 1)
            c.check("context new 行号", alpha?.hunks.first?.lines.first?.newLineNumber == 1)
            let deletion = alpha?.hunks.first?.lines.first { $0.kind == .deletion }
            c.check("deletion 行号", deletion?.oldLineNumber == 2)
            c.check("deletion 无 new 行号", deletion?.newLineNumber == nil)
            let addition = alpha?.hunks.first?.lines.first { $0.kind == .addition }
            c.check("addition 行号", addition?.newLineNumber == 2)
            c.check("addition 无 old 行号", addition?.oldLineNumber == nil)
            let renameFile = parsedDiffs.first { $0.newPath == "new name.txt" }
            c.check("rename oldPath", renameFile?.oldPath == "old name.txt")
            c.check("rename 无 hunk", renameFile?.hunks.isEmpty == true)
            let unicodeFile = parsedDiffs.first { $0.newPath == "uni-文.txt" }
            c.check("八进制路径反转义", unicodeFile != nil)

            let quotedDiff = "diff --git \"a/quote\\\"file.txt\" \"b/quote\\\"file.txt\"\n"
                + "--- \"a/quote\\\"file.txt\"\n+++ \"b/quote\\\"file.txt\"\n@@ -1 +1 @@\n-x\n+y\n"
            let quotedResult = try DiffParser.parse(Data(quotedDiff.utf8))
            c.check("带引号路径反转义", quotedResult.first?.newPath == "quote\"file.txt")

            let binaryDiff = "diff --git a/blob.bin b/blob.bin\nindex 1111111..2222222 100644\n"
                + "Binary files a/blob.bin and b/blob.bin differ\n"
            let binaryResult = try DiffParser.parse(Data(binaryDiff.utf8))
            c.check("二进制 diff kind", binaryResult.first?.kind == .binary)
            c.check("二进制 diff 无 hunk", binaryResult.first?.hunks.isEmpty == true)
            c.check("二进制 diff 路径", binaryResult.first?.newPath == "blob.bin")

            let noNewlineDiff = "diff --git a/n.txt b/n.txt\n--- a/n.txt\n+++ b/n.txt\n"
                + "@@ -1 +1 @@\n-a\n\\ No newline at end of file\n+b\n\\ No newline at end of file\n"
            let noNewlineResult = try DiffParser.parse(Data(noNewlineDiff.utf8))
            c.check("忽略 No newline 标记", noNewlineResult.first?.hunks.first?.lines.count == 2)
            c.check("No newline 后 additions", noNewlineResult.first?.additions == 1)
        }
    }

    // MARK: - Status

    private static func status(_ c: Checker) async {
        await c.run("GitRead status") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            try fixture.write("tracked.txt", "one\ntwo\n")
            try fixture.write("keep.txt", "keep\n")
            try fixture.write("mvsource.txt", "move me\n")
            try await fixture.commitAll("initial")

            let repo = try await fixture.repository()

            var snapshot = try await repo.status()
            c.check("干净工作区", snapshot.isClean)
            c.check("分支名 main", snapshot.branch.headline == "main")
            c.check("分支 OID 长度", snapshot.branch.oid?.count == 40)
            c.check("默认无 upstream", snapshot.branch.upstream == nil)
            c.equal("干净时 stashCount", snapshot.stashCount, 0)
            c.check("非 detached", !snapshot.branch.isDetached)

            // Untracked file whose name contains a space.
            try fixture.write("untracked file.txt", "new\n")
            snapshot = try await repo.status()
            let untracked = snapshot.entries.first { $0.path == "untracked file.txt" }
            c.check("untracked 条目存在", untracked != nil)
            c.check("untracked kind", untracked?.kind == .untracked)
            c.check("untracked 不算 staged", untracked?.isStaged == false)
            c.check("untracked 算 unstaged", untracked?.isUnstaged == true)

            // Unstaged modification.
            try fixture.write("tracked.txt", "one\nchanged\n")
            snapshot = try await repo.status()
            let modified = snapshot.entries.first { $0.path == "tracked.txt" }
            c.check("未暂存修改 workTreeStatus M", modified?.workTreeStatus == "M")
            c.check("未暂存修改 indexStatus .", modified?.indexStatus == ".")
            c.check("未暂存修改 unstaged", modified?.isUnstaged == true)
            c.check("未暂存修改非 staged", modified?.isStaged == false)

            // Staged new file, then a second unstaged edit on top of it.
            try fixture.write("staged.txt", "staged\n")
            try await fixture.gitChecked(["add", "staged.txt"])
            snapshot = try await repo.status()
            var staged = snapshot.entries.first { $0.path == "staged.txt" }
            c.check("暂存新增 indexStatus A", staged?.indexStatus == "A")
            c.check("暂存新增 workTreeStatus .", staged?.workTreeStatus == ".")
            c.check("暂存新增 staged", staged?.isStaged == true)

            try fixture.write("staged.txt", "staged\nunstaged\n")
            snapshot = try await repo.status()
            staged = snapshot.entries.first { $0.path == "staged.txt" }
            c.check("同文件 staged indexStatus 非 .", staged?.indexStatus != ".")
            c.check("同文件 unstaged workTreeStatus 非 .", staged?.workTreeStatus != ".")
            c.check("同文件同时 staged", staged?.isStaged == true)
            c.check("同文件同时 unstaged", staged?.isUnstaged == true)

            // Deletion (unstaged).
            try fixture.delete("keep.txt")
            snapshot = try await repo.status()
            let deleted = snapshot.entries.first { $0.path == "keep.txt" }
            c.check("删除条目存在", deleted != nil)
            c.check("删除 workTreeStatus D", deleted?.workTreeStatus == "D")
            c.check("删除 kind ordinary", deleted?.kind == .ordinary)

            // Rename through `git mv` (staged rename, original path in the extra
            // NUL record).
            try await fixture.gitChecked(["mv", "mvsource.txt", "renamed file.txt"])
            snapshot = try await repo.status()
            let renamed = snapshot.entries.first { $0.path == "renamed file.txt" }
            c.check("重命名 kind", renamed?.kind == .renamed)
            c.check("重命名 originalPath", renamed?.originalPath == "mvsource.txt")
            c.check("重命名 indexStatus R", renamed?.indexStatus == "R")
            c.check("重命名 displayPath", renamed?.displayPath == "mvsource.txt → renamed file.txt")

            // Stash count comes from a separate `git stash list` call.
            try await fixture.gitChecked(["stash", "push", "-m", "read layer stash"])
            snapshot = try await repo.status()
            c.equal("stash 计数", snapshot.stashCount, 1)
            c.check("stash 后分支仍为 main", snapshot.branch.headline == "main")

            // Detached HEAD still reports a branch block.
            try await fixture.gitChecked(["checkout", "--detach", "HEAD"])
            snapshot = try await repo.status()
            c.check("detached headline", snapshot.branch.headline == "(detached)")
            c.check("detached isDetached", snapshot.branch.isDetached)

            // Conflicts (`u` records).
            let conflictFixture = try await GitFixture.make()
            defer { conflictFixture.destroy() }
            try conflictFixture.write("conflict.txt", "base\n")
            try conflictFixture.write("deleted.txt", "base\n")
            try await conflictFixture.commitAll("base")
            let conflictRepo = try await conflictFixture.repository()
            try await conflictFixture.gitChecked(["checkout", "-b", "side"])
            try conflictFixture.write("conflict.txt", "side\n")
            try conflictFixture.delete("deleted.txt")
            try await conflictFixture.commitAll("side change")
            try await conflictFixture.gitChecked(["checkout", "main"])
            try conflictFixture.write("conflict.txt", "main\n")
            try conflictFixture.write("deleted.txt", "main\n")
            try await conflictFixture.commitAll("main change")
            let merge = try await conflictFixture.git(["merge", "side"])
            c.check("合并产生冲突", merge.exitCode != 0)
            let conflicted = try await conflictRepo.status()
            c.check("存在冲突条目", !conflicted.conflicts.isEmpty)
            let conflictEntry = conflicted.conflicts.first { $0.path == "conflict.txt" }
            c.check("冲突 kind unmerged", conflictEntry?.kind == .unmerged)
            c.check("冲突 isConflict", conflictEntry?.isConflict == true)

            let conflictDiff = try await conflictRepo.conflictDiff(path: "conflict.txt")
            c.check("冲突 diff 存在", conflictDiff != nil)
            c.equal("冲突 diff 路径", conflictDiff?.newPath, "conflict.txt")
            c.check(
                "冲突 diff 仅包含差异行",
                conflictDiff?.hunks.isEmpty == false &&
                    conflictDiff?.hunks.allSatisfy { hunk in
                        hunk.lines.allSatisfy { $0.kind != .context }
                    } == true
            )
            let conflictLines = conflictDiff?.hunks.flatMap(\.lines) ?? []
            c.check(
                "冲突 diff 左侧为当前分支版本",
                conflictLines.contains { $0.kind == .deletion && $0.text == "main" }
            )
            c.check(
                "冲突 diff 右侧为传入分支版本",
                conflictLines.contains { $0.kind == .addition && $0.text == "side" }
            )

            let deleteConflict = try await conflictRepo.conflictDiff(path: "deleted.txt")
            c.check(
                "单侧缺失冲突仍生成差异",
                deleteConflict?.hunks.isEmpty == false
                    && deleteConflict?.hunks.allSatisfy { hunk in
                        hunk.lines.allSatisfy { $0.kind != .context }
                    } == true
            )
            c.check(
                "单侧缺失冲突显示删除行",
                (deleteConflict?.hunks.flatMap(\.lines) ?? []).contains {
                    $0.kind == .deletion && $0.text == "main"
                }
            )
        }
    }

    // MARK: - Log

    private static func log(_ c: Checker) async {
        await c.run("GitRead log") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            try fixture.write("first.txt", "1\n")
            try await fixture.commitAll("first commit")
            try fixture.write("second.txt", "2\n")
            try await fixture.gitChecked(["add", "-A"])
            try await fixture.gitChecked(["commit", "-m", "second commit\n\nbody line one\nbody line two"])
            try fixture.write("first.txt", "1\n2\n")
            try await fixture.commitAll("third commit")

            let repo = try await fixture.repository()
            let commits = try await repo.log(limit: 10)
            c.equal("提交数量", commits.count, 3)
            c.check("最新提交主题", commits.first?.subject == "third commit")
            c.check("第二个提交主题", commits.count > 1 && commits[1].subject == "second commit")
            c.check("根提交主题", commits.last?.subject == "first commit")

            let head = try await repo.output(["rev-parse", "HEAD"])
            let root = try await repo.output(["rev-list", "--max-parents=0", "HEAD"])
            c.check("最新 OID 等于 HEAD", commits.first?.oid == head)
            c.check("最早提交是根提交", commits.last?.oid == root)
            c.check("根提交无 parent", commits.last?.parents.isEmpty == true)
            c.check("第二个提交 parent 是根提交", commits.count > 2 && commits[1].parents == [commits[2].oid])
            c.equal("作者名", commits[0].authorName, "Knot Tests")
            c.equal("作者邮箱", commits[0].authorEmail, "tests@knot.local")
            c.check("作者时间有效", commits[0].authorDate.timeIntervalSince1970 > 0)

            let second = commits.first { $0.subject == "second commit" }
            c.check("多行 body 保留", second?.body.contains("body line one\nbody line two") == true)
            c.check("decorations 含 HEAD -> main", commits.first?.decorations.contains("HEAD -> main") == true)
            c.check("decorations 无重复", commits.first?.decorations.count == Set(commits.first?.decorations ?? []).count)

            let limited = try await repo.log(limit: 2)
            c.equal("limit 生效", limited.count, 2)

            let skipped = try await repo.log(limit: 2, skip: 1)
            c.equal("skip 生效", skipped.count, 2)
            c.equal("skip 后首条主题", skipped.first?.subject, "second commit")
            c.equal("skip 后末条主题", skipped.last?.subject, "first commit")

            let filtered = try await repo.log(limit: 10, path: "second.txt")
            c.equal("path 过滤数量", filtered.count, 1)
            c.check("path 过滤主题", filtered.first?.subject == "second commit")

            let noAll = try await repo.log(limit: 10, all: false)
            c.equal("all=false 提交数量", noAll.count, 3)

            // An empty repository is a valid state, not an error.
            let emptyFixture = try await GitFixture.make()
            defer { emptyFixture.destroy() }
            let emptyRepo = try await emptyFixture.repository()
            let emptyLog = try await emptyRepo.log(limit: 5)
            c.equal("空仓库 log 为空", emptyLog.count, 0)
            let emptyStatus = try await emptyRepo.status()
            c.check("空仓库分支名为 main", emptyStatus.branch.headline == "main")
            c.check("空仓库尚无 OID", emptyStatus.branch.oid == nil)
            c.check("空仓库工作区干净", emptyStatus.isClean)
        }
    }

    // MARK: - Refs

    private static func refs(_ c: Checker) async {
        await c.run("GitRead refs") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            try fixture.write("a.txt", "a\n")
            try await fixture.commitAll("initial")
            let repo = try await fixture.repository()
            try await fixture.gitChecked(["branch", "feature"])
            try await fixture.gitChecked(["tag", "v1.0"])
            try await fixture.gitChecked(["tag", "-a", "v2.0", "-m", "release 2.0"])

            let refs = try await repo.refs()
            c.check("本地分支存在", refs.contains { $0.fullName == "refs/heads/main" })
            let main = refs.first { $0.fullName == "refs/heads/main" }
            c.check("main kind branch", main?.kind == .branch)
            c.check("main shortName", main?.shortName == "main")
            c.check("main isHead", main?.isHead == true)
            let feature = refs.first { $0.fullName == "refs/heads/feature" }
            c.check("feature kind branch", feature?.kind == .branch)
            c.check("feature 非 isHead", feature?.isHead == false)
            let lightTag = refs.first { $0.fullName == "refs/tags/v1.0" }
            c.check("轻量 tag kind", lightTag?.kind == .tag)
            c.check("轻量 tag shortName", lightTag?.shortName == "v1.0")
            let annotatedTag = refs.first { $0.fullName == "refs/tags/v2.0" }
            c.check("附注 tag kind", annotatedTag?.kind == .tag)
            c.check("refs OID 长度", refs.allSatisfy { $0.oid.count == 40 })
            c.check("HEAD 唯一", refs.filter(\.isHead).count == 1)
            c.check("refs 主题非空", lightTag?.subject == "initial")
        }
    }

    // MARK: - Tag details

    private static func tagDetails(_ c: Checker) async {
        await c.run("GitRead tag details") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            try fixture.write("a.txt", "a\n")
            try await fixture.commitAll("initial")
            let head = try await fixture.gitChecked(["rev-parse", "HEAD"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try await fixture.gitChecked([
                "-c", "user.name=Tag Author",
                "-c", "user.email=tag@example.com",
                "tag", "-a", "v1.0", "-m", "release 1.0",
            ])
            _ = try await fixture.gitChecked(["tag", "v0.9"])

            let repo = try await fixture.repository()
            let annotated = try await repo.tagDetails(named: "v1.0")
            c.check("附注标签识别", annotated.isAnnotated)
            c.equal("附注标签指向提交", annotated.targetOID, head)
            c.equal("附注标签打标签人", annotated.tagger?.name, "Tag Author")
            c.equal("附注标签打标签邮箱", annotated.tagger?.email, "tag@example.com")
            c.check("附注标签时间存在", annotated.taggedAt != nil)
            c.equal("附注标签说明", annotated.message, "release 1.0")
            c.equal("附注标签所属分支", annotated.branchName, "main")
            c.equal("附注标签目标提交主题", annotated.targetSubject, "initial")

            let lightweight = try await repo.tagDetails(named: "v0.9")
            c.check("轻量标签识别", !lightweight.isAnnotated)
            c.check("轻量标签无独立打标签人", lightweight.tagger == nil && lightweight.taggedAt == nil)
            c.equal("轻量标签指向提交", lightweight.targetOID, head)
            c.equal("轻量标签回退提交作者", lightweight.targetAuthor?.name, "Knot Tests")
            c.equal("轻量标签所属分支", lightweight.branchName, "main")
        }
    }

    // MARK: - Remotes

    private static func remotes(_ c: Checker) async {
        await c.run("GitRead remotes") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            try fixture.write("a.txt", "a\n")
            try await fixture.commitAll("initial")
            let repo = try await fixture.repository()

            try await fixture.gitChecked(["remote", "add", "origin", "https://example.com/x.git"])
            var remotes = try await repo.remotes()
            c.equal("远程数量", remotes.count, 1)
            c.check("远程名称", remotes.first?.name == "origin")
            c.check("fetch URL", remotes.first?.fetchURL == "https://example.com/x.git")
            c.check("缺少 push URL 时回退 fetch URL", remotes.first?.pushURL == "https://example.com/x.git")

            try await fixture.gitChecked(["remote", "add", "backup", "/tmp/backup.git"])
            try await fixture.gitChecked(["remote", "set-url", "--push", "backup", "ssh://example.com/backup.git"])
            remotes = try await repo.remotes()
            c.equal("两个远程", remotes.count, 2)
            let backup = remotes.first { $0.name == "backup" }
            c.check("backup fetch URL", backup?.fetchURL == "/tmp/backup.git")
            c.check("backup push URL", backup?.pushURL == "ssh://example.com/backup.git")
        }
    }

    // MARK: - Stashes

    private static func stashes(_ c: Checker) async {
        await c.run("GitRead stashes") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            try fixture.write("a.txt", "one\n")
            try await fixture.commitAll("initial")
            let repo = try await fixture.repository()

            try fixture.write("a.txt", "one\ntwo\n")
            try await fixture.gitChecked(["stash", "push", "-m", "work in progress"])

            let stashes = try await repo.stashes()
            c.equal("stash 数量", stashes.count, 1)
            c.check("stash index", stashes.first?.index == 0)
            c.check("stash reference", stashes.first?.reference == "stash@{0}")
            c.check("stash message", stashes.first?.message.contains("work in progress") == true)
            c.check("stash date", stashes.first?.date != nil)

            let snapshot = try await repo.status()
            c.equal("status stashCount", snapshot.stashCount, 1)
            c.check("stash 后工作区干净", snapshot.isClean)

            try await fixture.gitChecked(["stash", "pop"])
            let afterPop = try await repo.status()
            c.equal("pop 后 stashCount", afterPop.stashCount, 0)
        }
    }

    // MARK: - Operation state

    private static func operationState(_ c: Checker) async {
        await c.run("GitRead operationState") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            try fixture.write("a.txt", "a\n")
            try await fixture.commitAll("initial")
            let repo = try await fixture.repository()

            var state = await repo.operationState()
            c.check("初始 idle", state == .idle)

            let mergeHead = repo.gitDirectoryURL.appendingPathComponent("MERGE_HEAD")
            try "0123456789abcdef0123456789abcdef01234567\n".write(to: mergeHead, atomically: true, encoding: .utf8)
            state = await repo.operationState()
            c.check("MERGE_HEAD → merging", state == .merging)
            try FileManager.default.removeItem(at: mergeHead)
            state = await repo.operationState()
            c.check("删除 MERGE_HEAD → idle", state == .idle)

            let rebaseDir = repo.gitDirectoryURL.appendingPathComponent("rebase-merge")
            try FileManager.default.createDirectory(at: rebaseDir, withIntermediateDirectories: true)
            state = await repo.operationState()
            c.check("rebase-merge → rebasing", state == .rebasing)
            try FileManager.default.removeItem(at: rebaseDir)

            let cherryPickHead = repo.gitDirectoryURL.appendingPathComponent("CHERRY_PICK_HEAD")
            try "0123456789abcdef0123456789abcdef01234567\n".write(to: cherryPickHead, atomically: true, encoding: .utf8)
            state = await repo.operationState()
            c.check("CHERRY_PICK_HEAD → cherryPicking", state == .cherryPicking)
            try FileManager.default.removeItem(at: cherryPickHead)
        }
    }

    // MARK: - Working tree / staged diffs

    private static func diffWorkingTree(_ c: Checker) async {
        await c.run("GitRead diff working tree") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            var lines: [String] = []
            for index in 1...20 { lines.append("line\(index)") }
            try fixture.write("text.txt", lines.joined(separator: "\n") + "\n")
            try await fixture.commitAll("initial")
            let repo = try await fixture.repository()

            let cleanDiffs = try await repo.diffWorkingTree()
            c.equal("干净工作区 diff 为空", cleanDiffs.count, 0)

            // Two edits far apart produce two hunks.
            lines[1] = "line2 changed"
            lines[17] = "line18 changed"
            try fixture.write("text.txt", lines.joined(separator: "\n") + "\n")

            let diffs = try await repo.diffWorkingTree()
            c.equal("工作区变更文件数", diffs.count, 1)
            let textDiff = diffs.first
            c.check("工作区 diff kind text", textDiff?.kind == .text)
            c.check("工作区 oldPath", textDiff?.oldPath == "text.txt")
            c.check("工作区 newPath", textDiff?.newPath == "text.txt")
            c.check("多 hunk 数量", textDiff?.hunks.count == 2)
            c.check("工作区 additions", textDiff?.additions == 2)
            c.check("工作区 removals", textDiff?.removals == 2)

            let firstHunk = textDiff?.hunks.first
            c.check("第一处 hunk 头", firstHunk?.header == "@@ -1,5 +1,5 @@")
            c.equal("第一处 oldStart", firstHunk?.oldStart ?? -1, 1)
            c.equal("第一处 oldCount", firstHunk?.oldCount ?? -1, 5)
            c.equal("第一处 newStart", firstHunk?.newStart ?? -1, 1)
            c.check("第一处 context 行", firstHunk?.lines.first?.kind == .context)
            c.check("第一处 context 文本", firstHunk?.lines.first?.text == "line1")
            let firstDeletion = firstHunk?.lines.first { $0.kind == .deletion }
            c.check("第一处删除行号", firstDeletion?.oldLineNumber == 2)
            let firstAddition = firstHunk?.lines.first { $0.kind == .addition }
            c.check("第一处新增行号", firstAddition?.newLineNumber == 2)
            c.check("第一处新增文本", firstAddition?.text == "line2 changed")

            let secondHunk = textDiff?.hunks.last
            c.equal("第二处 oldStart", secondHunk?.oldStart ?? -1, 15)
            c.equal("第二处 oldCount", secondHunk?.oldCount ?? -1, 6)
            let secondAddition = secondHunk?.lines.first { $0.kind == .addition }
            c.check("第二处新增行号", secondAddition?.newLineNumber == 18)
            c.check("第二处新增文本", secondAddition?.text == "line18 changed")

            // Path-filtered work tree diff.
            let filtered = try await repo.diffWorkingTree(path: "text.txt")
            c.equal("path 过滤工作区 diff", filtered.count, 1)
            let noMatch = try await repo.diffWorkingTree(path: "missing.txt")
            c.equal("不匹配 path 的工作区 diff", noMatch.count, 0)

            // Literal pathspecs: filenames containing glob characters must not
            // match sibling files.
            try fixture.write("star*.txt", "star\n")
            try fixture.write("star1.txt", "star1\n")
            try await fixture.commitAll("glob names")
            try fixture.write("star*.txt", "star changed\n")
            try fixture.write("star1.txt", "star1 changed\n")
            let literal = try await repo.diffWorkingTree(path: "star*.txt")
            c.equal("含通配符路径只返回目标文件", literal.count, 1)
            c.check("含通配符路径文件正确", literal.first?.newPath == "star*.txt")
        }

        await c.run("GitRead diff staged") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            try fixture.write("a.txt", "one\n")
            try await fixture.commitAll("initial")
            let repo = try await fixture.repository()

            try fixture.write("a.txt", "one\ntwo\n")
            try await fixture.gitChecked(["add", "a.txt"])
            try fixture.write("a.txt", "one\ntwo\nthree\n")

            let stagedDiffs = try await repo.diffStaged()
            c.equal("暂存 diff 文件数", stagedDiffs.count, 1)
            let staged = stagedDiffs.first
            c.check("暂存 diff kind text", staged?.kind == .text)
            c.check("暂存 diff additions", staged?.additions == 1)
            c.check("暂存 diff removals", staged?.removals == 0)
            c.check("暂存 diff 新增文本", staged?.hunks.first?.lines.first { $0.kind == .addition }?.text == "two")

            let worktreeDiffs = try await repo.diffWorkingTree()
            c.equal("暂存后工作区 diff 文件数", worktreeDiffs.count, 1)
            let worktree = worktreeDiffs.first
            c.check("工作区 diff 只含未暂存增量", worktree?.additions == 1)
            c.check("工作区 diff 新增文本", worktree?.hunks.first?.lines.first { $0.kind == .addition }?.text == "three")
            c.check("工作区 diff 新增行号", worktree?.hunks.first?.lines.first { $0.kind == .addition }?.newLineNumber == 3)

            // Once committed both diffs are empty.
            try await fixture.commitAll("second")
            let afterCommitStaged = try await repo.diffStaged()
            let afterCommitWorktree = try await repo.diffWorkingTree()
            c.equal("提交后暂存 diff 为空", afterCommitStaged.count, 0)
            c.equal("提交后工作区 diff 为空", afterCommitWorktree.count, 0)

            // A staged rename carries the original path in rename from/to lines.
            try await fixture.gitChecked(["mv", "a.txt", "renamed a.txt"])
            let renameDiffs = try await repo.diffStaged()
            c.equal("暂存重命名文件数", renameDiffs.count, 1)
            c.check("暂存重命名 oldPath", renameDiffs.first?.oldPath == "a.txt")
            c.check("暂存重命名 newPath", renameDiffs.first?.newPath == "renamed a.txt")
            c.check("暂存重命名无 hunk", renameDiffs.first?.hunks.isEmpty == true)

            // A staged deletion is reported with deletions and equal paths.
            try await fixture.commitAll("rename")
            try await fixture.gitChecked(["rm", "renamed a.txt"])
            let deletionDiffs = try await repo.diffStaged()
            c.equal("暂存删除文件数", deletionDiffs.count, 1)
            c.check("暂存删除 oldPath", deletionDiffs.first?.oldPath == "renamed a.txt")
            c.check("暂存删除 newPath", deletionDiffs.first?.newPath == "renamed a.txt")
            c.equal("暂存删除 removals", deletionDiffs.first?.removals ?? -1, 3)
            c.equal("暂存删除 additions", deletionDiffs.first?.additions ?? -1, 0)
        }
    }

    // MARK: - Untracked diffs

    private static func diffUntracked(_ c: Checker) async {
        await c.run("GitRead diff untracked") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            try fixture.write("tracked.txt", "tracked\n")
            try await fixture.commitAll("initial")
            let repo = try await fixture.repository()

            try fixture.write("untracked.txt", "hello\nworld\n")
            let untracked = try await repo.diffUntracked(file: "untracked.txt")
            c.check("untracked diff 非空", untracked != nil)
            c.check("untracked kind", untracked?.kind == .untracked)
            c.check("untracked 单 hunk", untracked?.hunks.count == 1)
            c.check("untracked hunk 头", untracked?.hunks.first?.header == "@@ -0,0 +1,2 @@")
            c.equal("untracked additions", untracked?.additions ?? -1, 2)
            c.equal("untracked removals", untracked?.removals ?? -1, 0)
            let untrackedLines = untracked?.hunks.first?.lines
            c.check("untracked 第一行", untrackedLines?.first?.kind == .addition)
            c.check("untracked 第一行文本", untrackedLines?.first?.text == "hello")
            c.check("untracked 第一行 newLineNumber", untrackedLines?.first?.newLineNumber == 1)
            c.check("untracked 第一行无 oldLineNumber", untrackedLines?.first?.oldLineNumber == nil)
            c.check("untracked 第二行行号", untrackedLines?.last?.newLineNumber == 2)
            let worktreeDiff = try await repo.diffWorkingTree()
            c.check("untracked 不出现在工作区 diff", worktreeDiff.isEmpty)

            // Missing file → nil.
            let missing = try await repo.diffUntracked(file: "does-not-exist.txt")
            c.check("不存在的文件返回 nil", missing == nil)

            // Untracked binary (NUL byte).
            try Data([0x00, 0x01, 0x02, 0x0A, 0xFF]).write(to: fixture.url.appendingPathComponent("blob.bin"))
            let binary = try await repo.diffUntracked(file: "blob.bin")
            c.check("未跟踪二进制 kind", binary?.kind == .binary)
            c.check("未跟踪二进制无 hunk", binary?.hunks.isEmpty == true)
            c.check("未跟踪二进制路径", binary?.newPath == "blob.bin")
        }
    }

    // MARK: - Commit diffs

    private static func diffCommit(_ c: Checker) async {
        await c.run("GitRead diff commit") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            var lines: [String] = []
            for index in 1...20 { lines.append("line\(index)") }
            try fixture.write("text.txt", lines.joined(separator: "\n") + "\n")
            try Data([0x00, 0x01, 0x02, 0x0A]).write(to: fixture.url.appendingPathComponent("blob.bin"))
            try await fixture.commitAll("root commit")
            let repo = try await fixture.repository()

            let rootOID = try await repo.output(["rev-parse", "HEAD"])
            let rootDiffs = try await repo.diff(commit: rootOID)
            c.equal("根提交 diff 文件数", rootDiffs.count, 2)
            let rootText = rootDiffs.first { $0.newPath == "text.txt" }
            c.check("根提交文本 kind", rootText?.kind == .text)
            c.check("根提交文本新旧路径相同", rootText?.oldPath == "text.txt" && rootText?.newPath == "text.txt")
            c.check("根提交单 hunk", rootText?.hunks.count == 1)
            c.check("根提交新增 20 行", rootText?.additions == 20)
            c.check("根提交 hunk 头", rootText?.hunks.first?.header == "@@ -0,0 +1,20 @@")
            let rootBinary = rootDiffs.first { $0.newPath == "blob.bin" }
            c.check("根提交二进制 kind", rootBinary?.kind == .binary)
            c.check("根提交二进制无 hunk", rootBinary?.hunks.isEmpty == true)

            let rootTextOnly = try await repo.diff(commit: rootOID, path: "text.txt")
            c.equal("根提交 path 过滤", rootTextOnly.count, 1)

            // Second commit: text two-hunk change, binary change, new file.
            lines[1] = "line2 changed"
            lines[17] = "line18 changed"
            try fixture.write("text.txt", lines.joined(separator: "\n") + "\n")
            try Data([0x00, 0x01, 0xFF, 0x0A]).write(to: fixture.url.appendingPathComponent("blob.bin"))
            try fixture.write("newfile.txt", "alpha\nbeta\n")
            try await fixture.commitAll("second commit")

            let secondOID = try await repo.output(["rev-parse", "HEAD"])
            let changes = try await repo.diff(commit: secondOID)
            c.equal("提交 diff 文件数", changes.count, 3)
            let textChange = changes.first { $0.newPath == "text.txt" }
            c.check("提交文本 hunk 数", textChange?.hunks.count == 2)
            c.check("提交文本 additions", textChange?.additions == 2)
            c.check("提交文本 removals", textChange?.removals == 2)
            let binaryChange = changes.first { $0.newPath == "blob.bin" }
            c.check("提交二进制 kind", binaryChange?.kind == .binary)
            let newFile = changes.first { $0.newPath == "newfile.txt" }
            c.check("新增文件 kind text", newFile?.kind == .text)
            c.check("新增文件 oldPath 归一化", newFile?.oldPath == "newfile.txt")
            c.check("新增文件单 hunk", newFile?.hunks.count == 1)
            c.check("新增文件 hunk 头", newFile?.hunks.first?.header == "@@ -0,0 +1,2 @@")
            c.check("新增文件 additions", newFile?.additions == 2)

            let missingPathDiff = try await repo.diff(commit: secondOID, path: "missing.txt")
            c.equal("不存在的 path 的提交 diff 为空", missingPathDiff.count, 0)
        }
    }

    // MARK: - File content previews

    private static func fileContent(_ c: Checker) async {
        await c.run("GitRead file content") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            try fixture.write("notes.md", "v1\n")
            try await fixture.commitAll("initial")
            let repo = try await fixture.repository()
            let commitOID = try await repo.output(["rev-parse", "HEAD"])

            try fixture.write("notes.md", "v2 staged\n")
            try await fixture.gitChecked(["add", "notes.md"])
            try fixture.write("notes.md", "v3 worktree\n")

            let commitText = try await repo.textFile(path: "notes.md", source: .commit(commitOID))
            let indexText = try await repo.textFile(path: "notes.md", source: .index)
            let worktreeText = try await repo.textFile(path: "notes.md", source: .workingTree)
            c.equal("预览读取提交版本", commitText, "v1\n")
            c.equal("预览读取暂存版本", indexText, "v2 staged\n")
            c.equal("预览读取工作区版本", worktreeText, "v3 worktree\n")

            let missingWorktree = try await repo.textFile(path: "missing.md", source: .workingTree)
            let missingCommit = try await repo.textFile(path: "missing.md", source: .commit(commitOID))
            c.check("预览不存在的工作区文件返回 nil", missingWorktree == nil)
            c.check("预览不存在的提交文件返回 nil", missingCommit == nil)

            do {
                _ = try await repo.textFile(path: "../outside.md", source: .workingTree)
                c.check("预览拒绝越界路径", false)
            } catch is GitError {
                c.check("预览拒绝越界路径", true)
            }

            try Data([0x23, 0x20, 0x00, 0x0A]).write(
                to: fixture.url.appendingPathComponent("binary.md")
            )
            do {
                _ = try await repo.textFile(path: "binary.md", source: .workingTree)
                c.check("预览拒绝二进制文件", false)
            } catch is GitError {
                c.check("预览拒绝二进制文件", true)
            }
        }
    }

    // MARK: - Commit detail

    private static func commitDetail(_ c: Checker) async {
        await c.run("GitRead commitDetail") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            try fixture.write("a.txt", "one\n")
            try await fixture.commitAll("root commit")
            let repo = try await fixture.repository()
            let rootOID = try await repo.output(["rev-parse", "HEAD"])

            try fixture.write("b.txt", "two\n")
            try await fixture.gitChecked(["add", "-A"])
            try await fixture.gitChecked([
                "commit", "-m", "subject with body\n\nbody paragraph one\nbody paragraph two",
            ])
            let head = try await repo.output(["rev-parse", "HEAD"])

            let detail = try await repo.commitDetail(oid: head)
            c.check("commitDetail OID", detail.oid == head)
            c.check("commitDetail subject", detail.subject == "subject with body")
            c.check("commitDetail 多行 body", detail.body.contains("body paragraph one\nbody paragraph two"))
            c.equal("commitDetail 作者名", detail.authorName, "Knot Tests")
            c.equal("commitDetail 作者邮箱", detail.authorEmail, "tests@knot.local")
            c.check("commitDetail 作者时间", detail.authorDate.timeIntervalSince1970 > 0)
            c.equal("commitDetail parent 数", detail.parents.count, 1)
            c.check("commitDetail parent", detail.parents == [rootOID])
            c.check("commitDetail shortOID", detail.shortOID.count >= 7 && detail.oid.hasPrefix(detail.shortOID))

            let rootDetail = try await repo.commitDetail(oid: rootOID)
            c.check("根提交 detail", rootDetail.subject == "root commit")
            c.check("根提交 detail 无 parent", rootDetail.parents.isEmpty)
            c.check("根提交 detail body 为空", rootDetail.body.isEmpty)
        }
    }
}
