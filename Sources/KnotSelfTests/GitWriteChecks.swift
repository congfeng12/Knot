import Foundation
import GitKit
import RepoKit

/// Self checks for the GitKit write layer: hunk patch construction, path/hunk level
/// staging, commits, branches, tags, stash, reset, remotes and synchronisation.
public enum GitWriteChecks {
    public static func run(_ c: Checker) async {
        let passedBefore = c.passed
        await checkPatchBuilder(c)
        await checkHunkStaging(c)
        await checkFileStaging(c)
        await checkCommit(c)
        await checkBranches(c)
        await checkMergeIntoBranch(c)
        await checkBranchDetails(c)
        await checkBranchOriginRegression(c)
        await checkBranchDirectMergesAndStats(c)
        await checkIdentities(c)
        await checkTags(c)
        await checkStash(c)
        await checkResetAndDetached(c)
        await checkRemotes(c)
        await checkSynchronisation(c)
        await checkHTTPCredentialAskPass(c)
        await checkDivergedPullAndStrategy(c)
        await checkConflictResolution(c)
        await checkPullTargets(c)
        await checkMainBranchMergeGuard(c)
        await checkBatchMergeContinuesAfterFailure(c)
        let failed = c.failures.filter { $0.group.hasPrefix("GitWrite") }.count
        print("  GitWriteChecks: \(c.passed - passedBefore) 项通过，\(failed) 项失败")
    }
}

// MARK: - Groups

private extension GitWriteChecks {
    // MARK: HunkPatchBuilder

    static func checkPatchBuilder(_ c: Checker) async {
        await c.run("GitWrite HunkPatchBuilder") {
            let hunk1 = DiffHunk(
                header: "@@ -2,3 +2,4 @@ func",
                oldStart: 2,
                oldCount: 3,
                newStart: 2,
                newCount: 4,
                section: "func",
                lines: [
                    DiffLine(kind: .context, text: "line1"),
                    DiffLine(kind: .deletion, text: "old"),
                    DiffLine(kind: .addition, text: "new"),
                    DiffLine(kind: .addition, text: "extra"),
                    DiffLine(kind: .context, text: "tail"),
                ]
            )
            let hunk2 = DiffHunk(
                header: "@@ -20,2 +20,2 @@",
                oldStart: 20,
                oldCount: 2,
                newStart: 20,
                newCount: 2,
                section: "",
                lines: [
                    DiffLine(kind: .deletion, text: "x"),
                    DiffLine(kind: .addition, text: "y"),
                ]
            )
            let modified = FileDiff(
                oldPath: "src/file.txt",
                newPath: "src/file.txt",
                kind: .text,
                hunks: [hunk1, hunk2]
            )

            let expectedFirst = """
            diff --git a/src/file.txt b/src/file.txt
            --- a/src/file.txt
            +++ b/src/file.txt
            @@ -2,3 +2,4 @@ func
             line1
            -old
            +new
            +extra
             tail

            """
            let first = try patchString(file: modified, hunk: hunk1)
            c.equal("首个 hunk 的 patch 完全匹配", first, expectedFirst)
            c.check("patch 以换行结尾", first.hasSuffix("\n"))

            let expectedSecond = """
            diff --git a/src/file.txt b/src/file.txt
            --- a/src/file.txt
            +++ b/src/file.txt
            @@ -20,2 +20,2 @@
            -x
            +y

            """
            let second = try patchString(file: modified, hunk: hunk2)
            c.equal("第二个 hunk 只包含自身行", second, expectedSecond)
            c.check("第二个 patch 不含首个 hunk 的内容", !second.contains("line1") && !second.contains("extra"))
            c.check("无 section 时头部以 @@ 结尾", second.contains("@@ -20,2 +20,2 @@\n"))

            // New file: the old side is /dev/null.
            let creationHunk = DiffHunk(
                header: "@@ -0,0 +1,2 @@",
                oldStart: 0,
                oldCount: 0,
                newStart: 1,
                newCount: 2,
                section: "",
                lines: [
                    DiffLine(kind: .addition, text: "hello"),
                    DiffLine(kind: .addition, text: "world"),
                ]
            )
            let creation = FileDiff(
                oldPath: "/dev/null",
                newPath: "notes/new.md",
                kind: .text,
                hunks: [creationHunk]
            )
            let creationPatch = try patchString(file: creation, hunk: creationHunk)
            c.check("新增文件 --- 为 /dev/null", creationPatch.contains("--- /dev/null\n"))
            c.check("新增文件 +++ 为新路径", creationPatch.contains("+++ b/notes/new.md\n"))
            c.check("新增文件 diff 行使用新路径", creationPatch.contains("diff --git a/notes/new.md b/notes/new.md\n"))
            c.check("新增文件范围为 0,0", creationPatch.contains("@@ -0,0 +1,2 @@\n"))

            // Untracked diffs are creations as well.
            let untracked = FileDiff(
                oldPath: "notes/scratch.md",
                newPath: "notes/scratch.md",
                kind: .untracked,
                hunks: [creationHunk]
            )
            let untrackedPatch = try patchString(file: untracked, hunk: creationHunk)
            c.check("未跟踪文件视为新增（--- /dev/null）", untrackedPatch.contains("--- /dev/null\n"))

            // Deleted file: the new side is /dev/null.
            let deletionHunk = DiffHunk(
                header: "@@ -1,2 +0,0 @@",
                oldStart: 1,
                oldCount: 2,
                newStart: 0,
                newCount: 0,
                section: "",
                lines: [
                    DiffLine(kind: .deletion, text: "bye"),
                    DiffLine(kind: .deletion, text: "gone"),
                ]
            )
            let deletion = FileDiff(
                oldPath: "notes/old.md",
                newPath: "/dev/null",
                kind: .text,
                hunks: [deletionHunk]
            )
            let deletionPatch = try patchString(file: deletion, hunk: deletionHunk)
            c.check("删除文件 --- 为原路径", deletionPatch.contains("--- a/notes/old.md\n"))
            c.check("删除文件 +++ 为 /dev/null", deletionPatch.contains("+++ /dev/null\n"))
            c.check("删除文件 diff 行使用原路径", deletionPatch.contains("diff --git a/notes/old.md b/notes/old.md\n"))

            // Binary diffs cannot be represented as a text patch.
            let binary = FileDiff(oldPath: "logo.png", newPath: "logo.png", kind: .binary, hunks: [])
            await c.expectThrows(
                "二进制文件抛 invalidOutput",
                { _ = try HunkPatchBuilder.patch(file: binary, hunk: hunk1) },
                matching: isInvalidOutput
            )
        }
    }

    // MARK: Hunk level staging

    static func checkHunkStaging(_ c: Checker) async {
        await c.run("GitWrite hunk stage/unstage/discard") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            let repo = try await fixture.repository()

            try fixture.write("state.txt", numberedLines(40))
            try await fixture.commitAll("base")

            let modified = numberedLines(40, overrides: [2: "TWO", 38: "THIRTYEIGHT"])
            try fixture.write("state.txt", modified)

            let workDiff = try await parseDiffs(fixture, ["diff", "--", "state.txt"])
            c.equal("工作区 diff 解析出 1 个文件", workDiff.count, 1)
            guard let fileDiff = workDiff.first else { return }
            c.equal("工作区 diff 解析出 2 个 hunk", fileDiff.hunks.count, 2)
            guard fileDiff.hunks.count == 2 else { return }

            // Stage the first hunk only.
            try await repo.stage(hunk: fileDiff.hunks[0], in: fileDiff)
            var cached = try await output(fixture, ["diff", "--cached"])
            var unstaged = try await output(fixture, ["diff"])
            c.check("hunk1 进入暂存区", cached.contains("+TWO"))
            c.check("hunk2 未进入暂存区", !cached.contains("THIRTYEIGHT"))
            c.check("工作区仍保留 hunk2", unstaged.contains("+THIRTYEIGHT"))
            c.check("已暂存的 hunk1 不再出现在工作区 diff", !unstaged.contains("+TWO"))

            // Unstage that hunk again (patch built from the cached diff, as the UI does).
            let stagedDiff = parseText(cached)
            guard let stagedFile = stagedDiff.first, let stagedHunk = stagedFile.hunks.first else {
                c.check("暂存区 diff 可解析", false)
                return
            }
            try await repo.unstage(hunk: stagedHunk, in: stagedFile)
            cached = try await output(fixture, ["diff", "--cached"])
            unstaged = try await output(fixture, ["diff"])
            c.check("unstage 后暂存区为空", cached.isEmpty)
            c.check("unstage 后两处改动回到工作区", unstaged.contains("+TWO") && unstaged.contains("+THIRTYEIGHT"))

            // Stage hunk1 again, then discard hunk2 from the work tree.
            try await repo.stage(hunk: fileDiff.hunks[0], in: fileDiff)
            cached = try await output(fixture, ["diff", "--cached"])
            c.check("重新暂存 hunk1", cached.contains("+TWO"))

            let remainingDiff = try await parseDiffs(fixture, ["diff"])
            guard let remainingFile = remainingDiff.first, let remainingHunk = remainingFile.hunks.first else {
                c.check("剩余工作区 diff 可解析", false)
                return
            }
            try await repo.discard(hunk: remainingHunk, in: remainingFile)
            let content = try fixture.read("state.txt")
            let worktreeAfterDiscard = try await output(fixture, ["diff"])
            c.check("discard hunk2 后工作区只剩第一处改动", content.contains("TWO") && !content.contains("THIRTYEIGHT"))
            c.check("discard hunk2 后没有未暂存 diff", worktreeAfterDiscard.isEmpty)
            c.check("discard 不影响已暂存的 hunk1", cached.contains("+TWO"))

            // Re-applying an already staged hunk must fail with git's stderr attached.
            await c.expectThrows(
                "重复暂存同一 hunk 抛 commandFailed",
                { try await repo.stage(hunk: fileDiff.hunks[0], in: fileDiff) },
                matching: isCommandFailed
            )
            await c.expectThrows(
                "unstage 未暂存的 hunk 抛 commandFailed",
                { try await repo.unstage(hunk: fileDiff.hunks[1], in: fileDiff) },
                matching: isCommandFailed
            )

            // A later hunk keeps applying after an earlier hunk shifted the index.
            let offsetFixture = try await GitFixture.make()
            defer { cleanup(offsetFixture) }
            let offsetRepo = try await offsetFixture.repository()
            try offsetFixture.write("shift.txt", numberedLines(40))
            try await offsetFixture.commitAll("base")

            var shifted = ""
            for index in 1...40 {
                shifted += "line\(index)\n"
                if index == 2 { shifted += "INSERTED\n" }
            }
            shifted = shifted.replacingOccurrences(of: "line38\n", with: "THIRTYEIGHT\n")
            try offsetFixture.write("shift.txt", shifted)

            let shiftedDiff = try await parseDiffs(offsetFixture, ["diff", "--", "shift.txt"])
            guard let shiftedFile = shiftedDiff.first, shiftedFile.hunks.count == 2 else {
                c.check("插入 + 修改解析出 2 个 hunk", false)
                return
            }
            try await offsetRepo.stage(hunk: shiftedFile.hunks[0], in: shiftedFile)
            // Reuse the stale hunk object (line numbers from before hunk1 was staged).
            try await offsetRepo.stage(hunk: shiftedFile.hunks[1], in: shiftedFile)
            let shiftedCached = try await output(offsetFixture, ["diff", "--cached"])
            let shiftedWorktree = try await output(offsetFixture, ["diff"])
            c.check("先暂存插入 hunk 后仍可暂存后续 hunk（偏移）", shiftedCached.contains("+INSERTED") && shiftedCached.contains("+THIRTYEIGHT"))
            c.check("偏移暂存后工作区干净", shiftedWorktree.isEmpty)

            // Hunk level staging of a brand new (untracked) file.
            let creationFixture = try await GitFixture.make()
            defer { cleanup(creationFixture) }
            let creationRepo = try await creationFixture.repository()
            try creationFixture.write("seed.txt", "seed\n")
            try await creationFixture.commitAll("base")
            try creationFixture.write("notes/new.md", "hello\nworld\n")

            let creationHunk = DiffHunk(
                header: "@@ -0,0 +1,2 @@",
                oldStart: 0,
                oldCount: 0,
                newStart: 1,
                newCount: 2,
                section: "",
                lines: [
                    DiffLine(kind: .addition, text: "hello"),
                    DiffLine(kind: .addition, text: "world"),
                ]
            )
            let creationFile = FileDiff(
                oldPath: "notes/new.md",
                newPath: "notes/new.md",
                kind: .untracked,
                hunks: [creationHunk]
            )
            try await creationRepo.stage(hunk: creationHunk, in: creationFile)
            let creationStatus = try await output(creationFixture, ["status", "--porcelain"])
            let creationCached = try await output(creationFixture, ["diff", "--cached"])
            c.check("新增文件 hunk 暂存后进入 A 状态", creationStatus.contains("A  notes/new.md"))
            c.check("新增文件 hunk 暂存内容正确", creationCached.contains("+hello") && creationCached.contains("+world"))

            let newFileStagedDiff = try await parseDiffs(creationFixture, ["diff", "--cached"])
            guard let newFileStaged = newFileStagedDiff.first,
                  let newFileHunk = newFileStaged.hunks.first else {
                c.check("新增文件暂存 diff 可解析", false)
                return
            }
            try await creationRepo.unstage(hunk: newFileHunk, in: newFileStaged)
            let creationStatusAfter = try await output(creationFixture, ["status", "--porcelain", "-uall"])
            c.check("新增文件 hunk 取消暂存后恢复为未跟踪", creationStatusAfter.contains("?? notes/new.md"))
        }
    }

    // MARK: Path level staging

    static func checkFileStaging(_ c: Checker) async {
        await c.run("GitWrite file stage/unstage/discard") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            let repo = try await fixture.repository()

            try fixture.write("tracked.txt", "one\n")
            try fixture.write("gone.txt", "keep me\n")
            try await fixture.commitAll("base")

            // Stage / unstage / discard a modification.
            try fixture.write("tracked.txt", "one changed\n")
            try await repo.stage(paths: ["tracked.txt"])
            var cached = try await output(fixture, ["diff", "--cached"])
            var unstaged = try await output(fixture, ["diff"])
            c.check("stage 后改动进入暂存区", cached.contains("+one changed"))
            c.check("stage 后工作区没有未暂存改动", unstaged.isEmpty)

            try await repo.unstage(paths: ["tracked.txt"])
            cached = try await output(fixture, ["diff", "--cached"])
            unstaged = try await output(fixture, ["diff"])
            c.check("unstage 后暂存区为空", cached.isEmpty)
            c.check("unstage 后改动回到工作区", unstaged.contains("+one changed"))

            try await repo.discard(paths: ["tracked.txt"])
            c.check("discard 恢复文件内容", try fixture.read("tracked.txt") == "one\n")
            let cleanStatus = try await output(fixture, ["status", "--porcelain"])
            c.check("discard 后工作区干净", cleanStatus.isEmpty)

            // Deleted tracked file: stage, unstage and restore.
            try fixture.delete("gone.txt")
            try await repo.stage(paths: ["gone.txt"])
            let stagedDeletionStatus = try await output(fixture, ["status", "--porcelain"])
            c.check("删除被 stage（D 在暂存列）", stagedDeletionStatus.contains("D  gone.txt"))

            try await repo.unstage(paths: ["gone.txt"])
            let unstagedDeletionStatus = try await output(fixture, ["status", "--porcelain"])
            c.check("删除被 unstage（D 在工作区列）", unstagedDeletionStatus.contains(" D gone.txt"))

            try await repo.discard(paths: ["gone.txt"])
            c.check("discard 恢复被删除的已跟踪文件", try fixture.read("gone.txt") == "keep me\n")

            // Untracked file discard removes it from disk.
            try fixture.write("untracked.txt", "temp\n")
            try await repo.discard(paths: ["untracked.txt"])
            c.check("discard 删除未跟踪文件", !exists(fixture, "untracked.txt"))

            // Untracked directory discard removes the whole tree.
            try fixture.write("scratch/a.txt", "a\n")
            try fixture.write("scratch/nested/b.txt", "b\n")
            try await repo.discard(paths: ["scratch"])
            c.check("discard 删除未跟踪目录", !exists(fixture, "scratch"))

            // Batch staging.
            try fixture.write("first.txt", "1\n")
            try fixture.write("second.txt", "2\n")
            try await repo.stage(paths: ["first.txt", "second.txt"])
            let batchStatus = try await output(fixture, ["status", "--porcelain"])
            c.check("批量 stage 两个新文件", batchStatus.contains("A  first.txt") && batchStatus.contains("A  second.txt"))
            try await repo.unstage(paths: ["first.txt", "second.txt"])
            let batchStatusAfter = try await output(fixture, ["status", "--porcelain"])
            c.check("批量 unstage 恢复未跟踪", batchStatusAfter.contains("?? first.txt") && batchStatusAfter.contains("?? second.txt"))

            // Maven local repository artifacts are hidden from staged/unstaged lists.
            try fixture.write("src/Main.java", "class Main {}\n")
            let mavenArtifact = "~/devData/mavenrepository/org/apache/maven/maven-parent/22/maven-parent-22.pom"
            try fixture.write(mavenArtifact, "<project/>\n")
            try fixture.write(".m2/repository/org/apache/maven/demo.jar", "jar\n")
            let mavenStatus = try await repo.status()
            c.check(
                "Maven 本地仓库引用包不进入状态列表",
                !mavenStatus.entries.contains { $0.path.contains("mavenrepository") }
                    && !mavenStatus.entries.contains { $0.path.contains(".m2/repository/") }
            )
            c.check(
                "普通源文件仍进入状态列表",
                mavenStatus.unstaged.contains { $0.path == "src/Main.java" }
            )
            try await repo.stage(paths: [mavenArtifact])
            let stagedMavenStatus = try await repo.status()
            c.check(
                "已暂存 Maven 引用包也不进入暂存列表",
                !stagedMavenStatus.staged.contains { $0.path == mavenArtifact }
            )

            // Unstage in a repository without any commit uses the `git reset` fallback.
            let unbornFixture = try await GitFixture.make()
            defer { cleanup(unbornFixture) }
            let unbornRepo = try await unbornFixture.repository()
            try unbornFixture.write("initial.txt", "x\n")
            try await unbornRepo.stage(paths: ["initial.txt"])
            try await unbornRepo.unstage(paths: ["initial.txt"])
            let unbornStatus = try await output(unbornFixture, ["status", "--porcelain"])
            c.check("无提交仓库可 unstage（reset 回退）", unbornStatus.hasPrefix("?? initial.txt"))
        }
    }

    // MARK: Commit

    static func checkCommit(_ c: Checker) async {
        await c.run("GitWrite commit") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            let repo = try await fixture.repository()

            try fixture.write("a.txt", "1\n")
            try await repo.stage(paths: ["a.txt"])
            try await repo.commit(message: "first commit")
            var subject = try await output(fixture, ["log", "-1", "--format=%s"])
            var count = try await output(fixture, ["rev-list", "--count", "HEAD"])
            c.equal("提交消息通过 stdin 写入", subject, "first commit")
            c.equal("提交数", count, "1")
            let statusAfterCommit = try await output(fixture, ["status", "--porcelain"])
            c.check("提交后工作区干净", statusAfterCommit.isEmpty)

            // Multi-line message (subject + body).
            try fixture.write("a.txt", "2\n")
            try await repo.stage(paths: ["a.txt"])
            try await repo.commit(message: "subject line\n\nbody line")
            let body = try await output(fixture, ["log", "-1", "--format=%B"])
            c.check("提交正文保留", body.contains("body line"))

            // Amend replaces the tip and keeps the commit count.
            let beforeAmend = try await output(fixture, ["rev-parse", "HEAD"])
            count = try await output(fixture, ["rev-list", "--count", "HEAD"])
            try fixture.write("a.txt", "3\n")
            try await repo.stage(paths: ["a.txt"])
            try await repo.commit(message: "amended subject", amend: true)
            let afterAmend = try await output(fixture, ["rev-parse", "HEAD"])
            subject = try await output(fixture, ["log", "-1", "--format=%s"])
            let countAfterAmend = try await output(fixture, ["rev-list", "--count", "HEAD"])
            c.equal("amend 更新消息", subject, "amended subject")
            c.equal("amend 不增加提交数", countAfterAmend, count)
            c.notEqual("amend 产生新 oid", afterAmend, beforeAmend)
            c.check("amend 后的提交内容正确", try fixture.read("a.txt") == "3\n")

            // --allow-empty allows a commit without tree changes.
            count = try await output(fixture, ["rev-list", "--count", "HEAD"])
            try await repo.commit(message: "empty commit", allowEmpty: true)
            let countAfterEmpty = try await output(fixture, ["rev-list", "--count", "HEAD"])
            subject = try await output(fixture, ["log", "-1", "--format=%s"])
            c.equal("allowEmpty 增加提交数", countAfterEmpty, String((Int(count) ?? 0) + 1))
            c.equal("空提交消息", subject, "empty commit")

            // Without --allow-empty a clean tree is an error surfaced from git.
            await c.expectThrows(
                "无改动且未 allowEmpty 抛 commandFailed",
                { try await repo.commit(message: "should fail") },
                matching: isCommandFailed
            )
        }
    }

    // MARK: Branches

    static func checkMergeIntoBranch(_ c: Checker) async {
        await c.run("GitWrite mergeIntoBranch") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            try fixture.write("base.txt", "base\n")
            try await fixture.commitAll("base")
            let baseOID = try await output(fixture, ["rev-parse", "HEAD"])

            _ = try await fixture.gitChecked(["switch", "-c", "feature", baseOID])
            try fixture.write("feature.txt", "feature\n")
            try await fixture.commitAll("feature work")
            _ = try await fixture.gitChecked(["switch", "main"])
            try fixture.write("main.txt", "main\n")
            try await fixture.commitAll("main work")
            let mainOID = try await output(fixture, ["rev-parse", "main"])

            let repo = try await fixture.repository()
            try await repo.mergeIntoBranch(source: "main", target: "feature")
            let featureLine = try await output(
                fixture,
                ["rev-list", "--parents", "-n", "1", "feature"]
            )
            let featureFields = featureLine.split(separator: " ").map(String.init)
            c.check("非当前分支合并产生 merge commit", featureFields.count >= 3)
            c.check("非当前分支合并包含主分支父提交", featureFields.contains(mainOID))
            let checkedOutAfterMerge = try await output(
                fixture,
                ["symbolic-ref", "--short", "HEAD"]
            )
            c.equal("非当前分支合并保持当前分支", checkedOutAfterMerge, "main")
            let mainAfterMerge = try await output(fixture, ["rev-parse", "main"])
            c.equal("非当前分支合并保持主分支提交", mainAfterMerge, mainOID)
            let status = try await output(fixture, ["status", "--porcelain"])
            c.check("非当前分支合并后当前工作区干净", status.isEmpty)

            // Fast-forward target branch from main in a temporary worktree.
            _ = try await fixture.gitChecked(["branch", "fast", baseOID])
            try await repo.mergeIntoBranch(source: "main", target: "fast")
            let fastOID = try await output(fixture, ["rev-parse", "fast"])
            c.equal("非当前分支快进到主分支", fastOID, mainOID)
        }
    }

    static func checkBranches(_ c: Checker) async {
        await c.run("GitWrite branches") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            let repo = try await fixture.repository()

            try fixture.write("file.txt", "base\n")
            try await fixture.commitAll("base")
            let baseOID = try await output(fixture, ["rev-parse", "HEAD"])

            try await repo.createBranch("feature")
            var current = try await output(fixture, ["branch", "--show-current"])
            c.equal("createBranch 切换分支", current, "feature")
            let featureOID = try await output(fixture, ["rev-parse", "feature"])
            c.equal("新分支指向 HEAD", featureOID, baseOID)

            try await repo.switchTo(branch: "main")
            current = try await output(fixture, ["branch", "--show-current"])
            c.equal("switchTo 切换回 main", current, "main")

            try await repo.renameBranch("feature", to: "feature-renamed")
            let renamedNames = try await branchNames(fixture)
            c.check("renameBranch 生成新名字", renamedNames.contains("feature-renamed"))
            c.check("renameBranch 删除旧名字", !renamedNames.contains("feature"))

            // Create from an explicit start point without checking out.
            try await repo.createBranch("topic", startPoint: "main", checkout: false)
            current = try await output(fixture, ["branch", "--show-current"])
            let topicOID = try await output(fixture, ["rev-parse", "topic"])
            c.equal("checkout=false 不切换分支", current, "main")
            c.equal("startPoint 生效", topicOID, baseOID)

            // RepoSession must forward the selected start point, not silently
            // recreate the old “from HEAD” behaviour.
            let session = try await RepoSession(repository: repo)
            _ = try await session.createBranch(name: "session-topic", startPoint: "topic")
            current = try await output(fixture, ["branch", "--show-current"])
            let sessionOID = try await output(fixture, ["rev-parse", "session-topic"])
            c.equal("RepoSession 从指定分支创建并切换", current, "session-topic")
            c.equal("RepoSession 新分支指向指定基点", sessionOID, topicOID)
            try await repo.switchTo(branch: "main")
            try await repo.deleteBranch("session-topic")

            try await repo.deleteBranch("topic")
            let afterDelete = try await branchNames(fixture)
            c.check("deleteBranch 删除已合并分支", !afterDelete.contains("topic"))

            // A branch merged into HEAD must still be deletable when its
            // configured upstream is behind (the safe -d refusal case).
            try await fixture.gitChecked(["remote", "add", "origin", "/nonexistent/knot-test-origin.git"])
            try await repo.createBranch("merged-tracking", startPoint: "main", checkout: false)
            try await fixture.gitChecked(["checkout", "-q", "merged-tracking"])
            try fixture.write("merged-tracking.txt", "merged\n")
            try await fixture.commitAll("merged tracking feature")
            let mergedFeatureOID = try await output(fixture, ["rev-parse", "HEAD"])
            try await fixture.gitChecked(["checkout", "-q", "main"])
            try await fixture.gitChecked(["merge", "-q", "--ff-only", "merged-tracking"])
            let baseBeforeBranch = try await output(fixture, ["rev-parse", "main~1"])
            try await fixture.gitChecked(["update-ref", "refs/remotes/origin/merged-tracking", baseBeforeBranch])
            try await fixture.gitChecked(["branch", "--set-upstream-to=origin/merged-tracking", "merged-tracking"])
            let trackingRefusal = try await repo.run(
                ["branch", "-d", "--", "merged-tracking"]
            )
            c.check(
                "git branch -d 复现 upstream 未合并但 HEAD 已合并失败",
                trackingRefusal.exitCode != 0
                    && trackingRefusal.diagnosticText.contains("not yet merged to")
            )
            try await repo.deleteBranch("merged-tracking")
            let afterTrackingDelete = try await branchNames(fixture)
            c.check("deleteBranch 删除已合并到 HEAD 但 upstream 未合并的分支", !afterTrackingDelete.contains("merged-tracking"))
            let headAfterTrackingDelete = try await output(fixture, ["rev-parse", "HEAD"])
            c.equal("删除后 HEAD 提交不变", headAfterTrackingDelete, mergedFeatureOID)

            // The upstream-only fallback must not force-delete a truly unmerged branch.
            try await repo.createBranch("unmerged-tracking", startPoint: "main", checkout: false)
            try await fixture.gitChecked(["checkout", "-q", "unmerged-tracking"])
            try fixture.write("unmerged-tracking.txt", "not merged\n")
            try await fixture.commitAll("unmerged tracking feature")
            try await fixture.gitChecked(["checkout", "-q", "main"])
            try await fixture.gitChecked(["update-ref", "refs/remotes/origin/unmerged-tracking", baseBeforeBranch])
            try await fixture.gitChecked(["branch", "--set-upstream-to=origin/unmerged-tracking", "unmerged-tracking"])
            await c.expectThrows(
                "upstream 未合并且 HEAD 未合并的分支普通删除仍失败",
                { try await repo.deleteBranch("unmerged-tracking") },
                matching: isCommandFailed
            )
            let afterUnmergedTracking = try await branchNames(fixture)
            c.check("未合并分支未被误删", afterUnmergedTracking.contains("unmerged-tracking"))
            try await repo.deleteBranch("unmerged-tracking", force: true)

            // The primary branch stays protected even after checking out another
            // branch, so neither normal nor forced deletion can remove it.
            try await repo.createBranch("safe-landing", startPoint: "main")
            await c.expectThrows(
                "主分支禁止删除",
                { try await repo.deleteBranch("main") },
                matching: isProtectedBranch
            )
            await c.expectThrows(
                "主分支禁止强制删除",
                { try await repo.deleteBranch("main", force: true) },
                matching: isProtectedBranch
            )
            try await repo.switchTo(branch: "main")
            try await repo.deleteBranch("safe-landing")

            // An unmerged branch is only deleted with force.
            try await repo.createBranch("unmerged", startPoint: "main")
            try fixture.write("branch-only.txt", "only here\n")
            try await fixture.commitAll("branch commit")
            try await repo.switchTo(branch: "main")
            await c.expectThrows(
                "未合并分支普通删除失败",
                { try await repo.deleteBranch("unmerged") },
                matching: isCommandFailed
            )
            try await repo.deleteBranch("unmerged", force: true)
            let afterForce = try await branchNames(fixture)
            c.check("deleteBranch(force:) 删除未合并分支", !afterForce.contains("unmerged"))

            await c.expectThrows(
                "切换到不存在的分支抛 commandFailed",
                { try await repo.switchTo(branch: "does-not-exist") },
                matching: isCommandFailed
            )
        }
    }


    static func checkBranchDetails(_ c: Checker) async {
        await c.run("GitWrite branch details") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }

            try fixture.write("file.txt", "base\n")
            try await fixture.commitAll("base")
            let baseOID = try await output(fixture, ["rev-parse", "HEAD"])

            try await fixture.gitChecked(["switch", "-c", "feature", "main"])
            try fixture.write("feature.txt", "feature\n")
            try await fixture.commitAll("feature work")
            let featureBranchOID = try await output(fixture, ["rev-parse", "HEAD"])

            try await fixture.gitChecked(["switch", "-c", "side", "feature"])
            try fixture.write("side.txt", "side\n")
            try await fixture.commitAll("side work")
            let sideOID = try await output(fixture, ["rev-parse", "HEAD"])

            // Give the target branch a commit after the side branch was cut so
            // the merge produces a real merge commit instead of a fast-forward.
            try await fixture.gitChecked(["switch", "feature"])
            try fixture.write("feature-2.txt", "feature two\n")
            try await fixture.commitAll("feature work 2")
            try await fixture.gitChecked(["merge", "--no-edit", "side"])

            // Diverge main before merging feature for the same reason.
            try await fixture.gitChecked(["switch", "main"])
            try fixture.write("main.txt", "main\n")
            try await fixture.commitAll("main work")
            try await fixture.gitChecked(["merge", "--no-edit", "feature"])

            // A branch can advance after being merged. The relationship must
            // still be found through the merge base, not the current tip.
            try await fixture.gitChecked(["switch", "side"])
            try fixture.write("side-extra.txt", "advanced\n")
            try await fixture.commitAll("side advanced")
            try await fixture.gitChecked(["switch", "main"])

            // A different branch can point at the old merged tip and share the
            // same merge base. It must not masquerade as the merged branch.
            try await fixture.gitChecked(["branch", "side-lookalike", sideOID])

            let repo = try await fixture.repository()
            let session = try await RepoSession(repository: repo)

            let feature = try await session.branchDetails(name: "feature")
            c.equal("详情：feature 从 main 切出", feature.origin.branchName, "main")
            c.equal("详情：feature 创建来源来自 reflog", feature.origin.confidence, .reflog)
            c.equal("详情：feature 切出提交", feature.forkOID, baseOID)
            c.equal(
                "详情：feature 被 side 合并",
                feature.mergedIn.map(\.name),
                ["side"]
            )
            c.check(
                "详情：共享同一 tip 的旁支不算被合并",
                !feature.mergedIn.map(\.name).contains("side-lookalike")
            )
            c.equal(
                "详情：feature 合并到 main",
                feature.mergedInto.map(\.name),
                ["main"]
            )
            c.check(
                "详情：feature 被合并分支去重",
                Set(feature.mergedIn.map(\.name)).count == feature.mergedIn.count
            )
            c.check(
                "详情：feature 合并关系带 merge commit",
                feature.mergedIn.first?.oid?.isEmpty == false
            )
            c.check(
                "详情：合并关系记录的是 merge commit 而非旧分支 tip",
                feature.mergedIn.first?.oid != sideOID
            )
            c.equal(
                "详情：合并关系带操作人",
                feature.mergedIn.first?.authors.first?.name,
                "Knot Tests"
            )
            c.equal(
                "详情：切出点带操作人",
                feature.origin.authors.first?.name,
                "Knot Tests"
            )

            let side = try await session.branchDetails(name: "side")
            c.equal("详情：side 从 feature 切出", side.origin.branchName, "feature")
            c.check("详情：side 没有被合并进来的分支", side.mergedIn.isEmpty)
            c.equal("详情：side 合并到 feature", side.mergedInto.map(\.name), ["feature"])
            c.equal("详情：side 原点为切出提交", side.origin.commitOID, featureBranchOID)
            c.equal(
                "详情：side 切出点带操作人",
                side.origin.authors.first?.name,
                "Knot Tests"
            )

            let commitStats = try await repo.commitStatistics(oid: featureBranchOID)
            c.equal("提交统计：新增文件", commitStats.addedFiles, 1)
            c.equal("提交统计：删除文件", commitStats.deletedFiles, 0)
            c.equal("提交统计：修改文件", commitStats.modifiedFiles, 0)
            c.equal("提交统计：新增文件列表", commitStats.addedFilePaths, ["feature.txt"])
            c.check(
                "提交统计：删除与修改文件列表为空",
                commitStats.deletedFilePaths.isEmpty && commitStats.modifiedFilePaths.isEmpty
            )
            let containing = try await repo.branchesContaining(commit: featureBranchOID)
            c.check("提交所属分支包含 feature", containing.contains("feature"))
            c.check("提交所属分支包含 side", containing.contains("side"))
            let originForFeature = try await repo.commitOriginBranch(commit: featureBranchOID)
            let originForBase = try await repo.commitOriginBranch(commit: baseOID)
            c.equal("提交所属分支：feature 提交归属 feature", originForFeature, "feature")
            c.equal("提交所属分支：初始提交归属 main", originForBase, "main")

            let main = try await session.branchDetails(name: "main")
            c.equal("详情：main 被 feature 合并", main.mergedIn.map(\.name), ["feature"])
            c.check("详情：main 没有合并到其他分支", main.mergedInto.isEmpty)

            // Remote counterpart: the sheet reports where the tracked remote
            // branch was cut from, not just the local reflog entry.
            let mainTip = try await fixture.gitChecked(["rev-parse", "main"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try await fixture.gitChecked(["config", "remote.origin.url", "https://example.com/repo.git"])
            _ = try await fixture.gitChecked(["config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"])
            _ = try await fixture.gitChecked(["update-ref", "refs/remotes/origin/main", mainTip])

            // A branch created from main and then pushed: origin/main must be
            // recognised as its remote fork, at the main tip commit.
            _ = try await fixture.gitChecked(["switch", "-c", "topic", "main"])
            try fixture.write("topic.txt", "topic\n")
            try fixture.write("file.txt", "modified by topic\n")
            try fixture.delete("feature.txt")
            try await fixture.commitAll("topic commit")
            let topicTip = try await fixture.gitChecked(["rev-parse", "topic"])
                .stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try await fixture.gitChecked(["update-ref", "refs/remotes/origin/topic", topicTip])
            _ = try await fixture.gitChecked(["branch", "--set-upstream-to=origin/topic", "topic"])

            // A stale old branch is an ancestor of the whole repository, while
            // the real parent (main) has advanced after the branch was cut.
            // The nearest fork point must win instead of the stale ancestor.
            try await fixture.gitChecked(["switch", "main"])
            try fixture.write("main-after-topic.txt", "advanced\n")
            try await fixture.commitAll("main advanced after topic")
            let newerMainTip = try await output(fixture, ["rev-parse", "main"])
            _ = try await fixture.gitChecked(["update-ref", "refs/remotes/origin/main", newerMainTip])
            _ = try await fixture.gitChecked(["update-ref", "refs/remotes/origin/old-gray", baseOID])

            let remoteSession = try await RepoSession(repository: repo)
            let remoteTopic = try await remoteSession.branchDetails(name: "topic")
            c.equal("详情：记录远端对应分支", remoteTopic.upstreamName, "origin/topic")
            c.equal(
                "详情：远端分支从 origin/main 切出",
                remoteTopic.remoteOrigin?.branchName,
                "origin/main"
            )
            c.equal(
                "详情：远端切出节点为 main 尖端",
                remoteTopic.remoteOrigin?.commitOID,
                mainTip
            )
            c.equal(
                "详情：远端切出为推断结果",
                remoteTopic.remoteOrigin?.confidence,
                .inferred
            )
            c.equal("详情：远端统计的提交数", remoteTopic.remoteStatistics?.commitCount, 1)
            c.equal("详情：远端统计的新增文件数", remoteTopic.remoteStatistics?.addedFiles, 1)
            c.equal("详情：远端统计的删除文件数", remoteTopic.remoteStatistics?.deletedFiles, 1)
            c.equal("详情：远端统计的修改文件数", remoteTopic.remoteStatistics?.modifiedFiles, 1)
            c.equal(
                "详情：远端统计新增文件列表",
                remoteTopic.remoteStatistics?.addedFilePaths,
                ["topic.txt"]
            )
            c.equal(
                "详情：远端统计删除文件列表",
                remoteTopic.remoteStatistics?.deletedFilePaths,
                ["feature.txt"]
            )
            c.equal(
                "详情：远端统计修改文件列表",
                remoteTopic.remoteStatistics?.modifiedFilePaths,
                ["file.txt"]
            )
            c.equal("详情：远端统计对应远端尖端", remoteTopic.remoteTipOID, topicTip)
            c.check("详情：本地切出时间来自 reflog", remoteTopic.origin.createdAt != nil)
            c.check("详情：远端切出时间有值", remoteTopic.remoteOrigin?.createdAt != nil)
            c.check(
                "详情：没有远端对应分支时不编造远端来源",
                main.upstreamName == nil && main.remoteOrigin == nil
            )
        }
    }

    // MARK: Branch origin regression

    /// Reproduces the perf repository's `bug/cf_bug_20261211` shape: the
    /// tracked remote branch is at the same commit as origin/master, while an
    /// unrelated old remote branch has a closer merge base than origin/main.
    /// The remote origin must be origin/master, and the self-tracking reflog
    /// entry must not be reported as a separate local parent branch.
    static func checkBranchOriginRegression(_ c: Checker) async {
        await c.run("GitWrite branch origin regression") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }

            try fixture.write("base.txt", "base\n")
            try await fixture.commitAll("base")
            let baseOID = try await output(fixture, ["rev-parse", "HEAD"])

            try fixture.write("c1.txt", "c1\n")
            try await fixture.commitAll("c1")
            try fixture.write("c2.txt", "c2\n")
            try await fixture.commitAll("c2")

            // Old unrelated branch starts from c2 and adds its own commit. Its
            // merge base with masterTip is closer than origin/main's base.
            try await fixture.gitChecked(["switch", "-c", "001-refactor-jumpback-behavior"])
            try fixture.write("old.txt", "old\n")
            try await fixture.commitAll("old branch work")
            let oldTip = try await output(fixture, ["rev-parse", "HEAD"])

            try await fixture.gitChecked(["switch", "main"])
            try fixture.write("c3.txt", "c3\n")
            try await fixture.commitAll("master work")
            let masterTip = try await output(fixture, ["rev-parse", "HEAD"])

            _ = try await fixture.gitChecked(["config", "remote.origin.url", "https://example.com/repo.git"])
            _ = try await fixture.gitChecked(["config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"])
            _ = try await fixture.gitChecked(["update-ref", "refs/remotes/origin/master", masterTip])
            _ = try await fixture.gitChecked(["update-ref", "refs/remotes/origin/main", baseOID])
            _ = try await fixture.gitChecked([
                "update-ref", "refs/remotes/origin/001-refactor-jumpback-behavior", oldTip,
            ])
            _ = try await fixture.gitChecked([
                "update-ref", "refs/remotes/origin/bug/cf_bug_20261211", masterTip,
            ])

            // Local tracking branch created from the same-named remote branch:
            // its creation reflog is the remote counterpart itself. Change the
            // committer identity first so the branch creator differs from the
            // author of the fork commit.
            _ = try await fixture.gitChecked(["config", "user.name", "Branch Creator"])
            _ = try await fixture.gitChecked(["config", "user.email", "creator@example.com"])
            _ = try await fixture.gitChecked([
                "switch", "-c", "bug/cf_bug_20261211",
                "--track", "origin/bug/cf_bug_20261211",
            ])

            let repo = try await fixture.repository()
            let session = try await RepoSession(repository: repo)
            let details = try await session.branchDetails(name: "bug/cf_bug_20261211")
            c.equal(
                "perf 场景：远端切出分支为 origin/master",
                details.remoteOrigin?.branchName,
                "origin/master"
            )
            c.equal(
                "perf 场景：远端切出节点为 master 尖端",
                details.remoteOrigin?.commitOID,
                masterTip
            )
            c.equal(
                "perf 场景：自身上游 reflog 不当作本地切出分支",
                details.origin.branchName,
                nil
            )
            c.equal(
                "perf 场景：切出人取自定义分支的 reflog 操作人",
                details.remoteOrigin?.authors.first?.name,
                "Branch Creator"
            )
            let oldOrigin = try await repo.commitOriginBranch(commit: oldTip)
            let masterOrigin = try await repo.commitOriginBranch(commit: masterTip)
            c.equal(
                "perf 场景：仍能识别旧分支的提交归属",
                oldOrigin,
                "001-refactor-jumpback-behavior"
            )
            c.equal("perf 场景：master 提交归属 main", masterOrigin, "main")
        }
    }

    // MARK: Direct merges & remote statistics

    static func checkBranchDirectMergesAndStats(_ c: Checker) async {
        await c.run("GitWrite branch direct merges and remote stats") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }

            try fixture.write("base.txt", "base\n")
            try await fixture.commitAll("base")
            let baseOID = try await output(fixture, ["rev-parse", "HEAD"])

            // main merges an unrelated branch; that merge happened on main and
            // must not be attributed to a branch later fast-forwarded to main.
            try await fixture.gitChecked(["switch", "-c", "side"])
            try fixture.write("side.txt", "side\n")
            try await fixture.commitAll("side work")
            try await fixture.gitChecked(["switch", "main"])
            try fixture.write("main.txt", "main\n")
            try await fixture.commitAll("main work")
            try await fixture.gitChecked(["merge", "--no-edit", "side"])

            // bug starts at base, commits work; main merges bug, then bug
            // fast-forwards to main (reflog: "merge main: Fast-forward").
            try await fixture.gitChecked(["switch", "-c", "bug", baseOID])
            try fixture.write("bug.txt", "bug\n")
            try await fixture.commitAll("bug work")
            try await fixture.gitChecked(["switch", "main"])
            try await fixture.gitChecked(["merge", "--no-edit", "bug"])
            let mainTip = try await output(fixture, ["rev-parse", "HEAD"])
            try await fixture.gitChecked(["switch", "bug"])
            try await fixture.gitChecked(["merge", "--ff-only", "main"])
            let bugHeadAfterFF = try await output(fixture, ["rev-parse", "HEAD"])
            c.equal("bug 快进到 main", bugHeadAfterFF, mainTip)

            _ = try await fixture.gitChecked(["config", "remote.origin.url", "https://example.com/repo.git"])
            _ = try await fixture.gitChecked(["config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"])
            _ = try await fixture.gitChecked(["update-ref", "refs/remotes/origin/master", mainTip])
            _ = try await fixture.gitChecked(["update-ref", "refs/remotes/origin/bug", mainTip])
            _ = try await fixture.gitChecked(["branch", "--set-upstream-to=origin/bug", "bug"])

            let repo = try await fixture.repository()
            let session = try await RepoSession(repository: repo)
            let details = try await session.branchDetails(name: "bug")

            c.equal("直接合并来源仅包含 main", details.mergedIn.map(\.name), ["main"])
            c.check(
                "不把 main 上历史合并算进本分支",
                !details.mergedIn.map(\.name).contains("side")
            )
            c.equal("快进后的远端切出分支", details.remoteOrigin?.branchName, "origin/master")
            c.equal("远端切出点为本地创建提交", details.remoteOrigin?.commitOID, baseOID)
            c.check(
                "远端统计非零提交",
                (details.remoteStatistics?.commitCount ?? 0) > 0
            )
            c.check(
                "远端统计有文件改动",
                (details.remoteStatistics?.totalFiles ?? 0) > 0
            )
        }
    }

    // MARK: Tags

    static func checkIdentities(_ c: Checker) async {
        await c.run("GitWrite identities") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            let repo = try await fixture.repository()

            let initialIdentity = await repo.localIdentity()
            c.equal(
                "身份：fixture 初始本地身份",
                initialIdentity?.name,
                "Knot Tests"
            )

            try await repo.setLocalIdentity(name: "Project Author", email: "project@knot.local")
            let projectIdentity = await repo.localIdentity()
            c.equal(
                "身份：写入项目级姓名",
                projectIdentity?.name,
                "Project Author"
            )
            c.equal(
                "身份：写入项目级邮箱",
                projectIdentity?.email,
                "project@knot.local"
            )
            let effectiveProject = await repo.configuredAuthorIdentity()
            c.equal(
                "身份：读取当前项目生效姓名",
                effectiveProject.name,
                "Project Author"
            )
            c.equal(
                "身份：读取当前项目生效邮箱",
                effectiveProject.email,
                "project@knot.local"
            )
            let localFields = await repo.localAuthorIdentity()
            c.equal("身份：读取项目级局部姓名", localFields.name, "Project Author")
            c.equal("身份：读取项目级局部邮箱", localFields.email, "project@knot.local")

            try await repo.clearLocalIdentity()
            let clearedIdentity = await repo.localIdentity()
            c.check("身份：清除后不再有项目级覆盖", clearedIdentity == nil)

            // Restore the fixture identity so later commit-based tests remain
            // independent of the machine's global Git configuration.
            try await repo.setLocalIdentity(name: "Knot Tests", email: "tests@knot.local")

            // Exercise the settings-only global path without touching the
            // developer's real ~/.gitconfig by pointing Git at a temp file.
            let globalURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-global-\(UUID().uuidString).gitconfig")
            defer { try? FileManager.default.removeItem(at: globalURL) }
            let isolatedExecutor = GitExecutor(
                executableURL: repo.executor.executableURL,
                baseEnvironment: [
                    "GIT_CONFIG_GLOBAL": globalURL.path,
                    "GIT_CONFIG_SYSTEM": "/dev/null",
                ]
            )
            let absent = await GitRepository.globalIdentity(using: isolatedExecutor)
            c.check("身份：隔离的全局配置初始为空", absent == nil)
            try await GitRepository.setGlobalIdentity(
                name: "Global Author",
                email: "global@knot.local",
                using: isolatedExecutor
            )
            let global = await GitRepository.globalIdentity(using: isolatedExecutor)
            c.equal("身份：写入隔离的全局姓名", global?.name, "Global Author")
            c.equal("身份：写入隔离的全局邮箱", global?.email, "global@knot.local")

            let globalFields = await GitRepository.globalAuthorIdentity(using: isolatedExecutor)
            c.equal("身份：读取隔离的全局姓名字段", globalFields.name, "Global Author")
            c.equal("身份：读取隔离的全局邮箱字段", globalFields.email, "global@knot.local")

            let home = FileManager.default.homeDirectoryForCurrentUser
            _ = try await isolatedExecutor.output(
                ["config", "--global", "--unset-all", "user.email"],
                in: home
            )
            let partial = await GitRepository.globalAuthorIdentity(using: isolatedExecutor)
            c.equal("身份：缺少邮箱时仍读取姓名", partial.name, "Global Author")
            c.check("身份：缺少邮箱时邮箱字段为 nil", partial.email == nil)
        }
    }

    // MARK: Tags

    static func checkTags(_ c: Checker) async {
        await c.run("GitWrite tags") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            let repo = try await fixture.repository()

            try fixture.write("file.txt", "one\n")
            try await fixture.commitAll("base")
            let firstOID = try await output(fixture, ["rev-parse", "HEAD"])

            try await repo.createTag(name: "v1")
            var tagOID = try await output(fixture, ["rev-parse", "v1^{commit}"])
            var tagNames = try await tagList(fixture)
            c.equal("createTag 指向 HEAD", tagOID, firstOID)
            c.check("tag 列表包含 v1", tagNames.contains("v1"))

            try fixture.write("file.txt", "two\n")
            try await fixture.commitAll("second")
            try await repo.createTag(name: "v0", reference: firstOID)
            tagOID = try await output(fixture, ["rev-parse", "v0^{commit}"])
            c.equal("createTag(reference:) 指向指定提交", tagOID, firstOID)

            await c.expectThrows(
                "重复创建标签抛 commandFailed",
                { try await repo.createTag(name: "v1") },
                matching: isCommandFailed
            )

            try await repo.deleteTag(name: "v1")
            tagNames = try await tagList(fixture)
            c.check("deleteTag 删除标签", !tagNames.contains("v1"))
            c.check("deleteTag 不影响其他标签", tagNames.contains("v0"))

            await c.expectThrows(
                "删除不存在的标签抛 commandFailed",
                { try await repo.deleteTag(name: "v-missing") },
                matching: isCommandFailed
            )
        }
    }

    // MARK: Stash

    static func checkStash(_ c: Checker) async {
        await c.run("GitWrite stash") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            let repo = try await fixture.repository()

            try fixture.write("tracked.txt", "base\n")
            try await fixture.commitAll("base")

            // push / apply / drop.
            try fixture.write("tracked.txt", "changed\n")
            try await repo.stash(message: "wip message")
            var status = try await output(fixture, ["status", "--porcelain"])
            var stashText = try await output(fixture, ["stash", "list"])
            c.check("stash 后工作区干净", status.isEmpty)
            c.check("stash 列表包含消息", stashText.contains("wip message"))
            c.equal("stash 数量为 1", stashCount(stashText), 1)

            try await repo.applyStash(index: 0)
            stashText = try await output(fixture, ["stash", "list"])
            c.equal("applyStash 恢复改动", try fixture.read("tracked.txt"), "changed\n")
            c.equal("apply 后 stash 仍保留", stashCount(stashText), 1)

            try await repo.dropStash(index: 0)
            stashText = try await output(fixture, ["stash", "list"])
            c.equal("dropStash 后 stash 清空", stashText, "")

            // Reset the work tree for the next scenario.
            try await repo.discard(paths: ["tracked.txt"])
            c.equal("准备下一次 stash 的干净工作区", try fixture.read("tracked.txt"), "base\n")

            // push -u / pop.
            try fixture.write("tracked.txt", "pop me\n")
            try fixture.write("untracked.txt", "u\n")
            try await repo.stash(message: "pop me", includeUntracked: true)
            status = try await output(fixture, ["status", "--porcelain"])
            stashText = try await output(fixture, ["stash", "list"])
            c.check("-u stash 后工作区干净（含未跟踪文件）", status.isEmpty)
            c.check("-u stash 移除未跟踪文件", !exists(fixture, "untracked.txt"))
            c.equal("-u stash 数量为 1", stashCount(stashText), 1)

            try await repo.applyStash(index: 0, pop: true)
            stashText = try await output(fixture, ["stash", "list"])
            c.equal("pop 恢复已跟踪改动", try fixture.read("tracked.txt"), "pop me\n")
            c.check("pop 恢复未跟踪文件", exists(fixture, "untracked.txt"))
            c.equal("pop 后 stash 清空", stashText, "")
        }
    }

    // MARK: Reset and detached HEAD

    static func checkResetAndDetached(_ c: Checker) async {
        await c.run("GitWrite reset") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            let repo = try await fixture.repository()

            try fixture.write("value.txt", "v0\n")
            try await fixture.commitAll("c0")
            let oid0 = try await output(fixture, ["rev-parse", "HEAD"])

            try fixture.write("value.txt", "v1\n")
            try await fixture.commitAll("c1")
            try fixture.write("value.txt", "v2\n")
            try await fixture.commitAll("c2")

            try await repo.reset(to: oid0, mode: .soft)
            let softHead = try await output(fixture, ["rev-parse", "HEAD"])
            let softCached = try await output(fixture, ["diff", "--cached"])
            c.equal("soft reset 移动 HEAD", softHead, oid0)
            c.check("soft reset 保留暂存区", softCached.contains("+v2"))
            c.equal("soft reset 保留工作区", try fixture.read("value.txt"), "v2\n")

            try await repo.reset(to: oid0, mode: .mixed)
            let mixedCached = try await output(fixture, ["diff", "--cached"])
            c.check("mixed reset 清空暂存区", mixedCached.isEmpty)
            c.equal("mixed reset 保留工作区", try fixture.read("value.txt"), "v2\n")

            try await repo.reset(to: oid0, mode: .hard)
            let hardCached = try await output(fixture, ["diff", "--cached"])
            let hardStatus = try await output(fixture, ["status", "--porcelain"])
            c.check("hard reset 丢弃暂存区", hardCached.isEmpty)
            c.equal("hard reset 恢复工作区", try fixture.read("value.txt"), "v0\n")
            c.check("hard reset 后工作区干净", hardStatus.isEmpty)
        }

        await c.run("GitWrite checkoutDetached") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            let repo = try await fixture.repository()

            try fixture.write("value.txt", "v0\n")
            try await fixture.commitAll("c0")
            let oid0 = try await output(fixture, ["rev-parse", "HEAD"])
            try fixture.write("value.txt", "v1\n")
            try await fixture.commitAll("c1")

            try await repo.checkoutDetached(oid: oid0)
            let detachedHead = try await output(fixture, ["rev-parse", "HEAD"])
            let symbolic = try await fixture.git(["symbolic-ref", "-q", "HEAD"]).exitCode
            c.equal("checkoutDetached 指向目标提交", detachedHead, oid0)
            c.notEqual("checkoutDetached 处于游离 HEAD", symbolic, 0)
            c.equal("checkoutDetached 恢复该提交的工作区内容", try fixture.read("value.txt"), "v0\n")

            try await repo.switchTo(branch: "main")
            let branch = try await output(fixture, ["branch", "--show-current"])
            c.equal("从游离 HEAD 切回分支", branch, "main")
        }
    }

    // MARK: Remotes

    static func checkRemotes(_ c: Checker) async {
        await c.run("GitWrite remotes") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            let repo = try await fixture.repository()

            try fixture.write("file.txt", "one\n")
            try await fixture.commitAll("base")

            try await repo.addRemote(name: "upstream", url: "https://example.com/knot.git")
            let remoteNames = try await output(fixture, ["remote"])
            let remoteURL = try await output(fixture, ["remote", "get-url", "upstream"])
            c.equal("addRemote 添加远程", remoteNames, "upstream")
            c.equal("addRemote 写入 URL", remoteURL, "https://example.com/knot.git")

            try await repo.removeRemote(name: "upstream")
            let afterRemove = try await output(fixture, ["remote"])
            c.check("removeRemote 移除远程", afterRemove.isEmpty)

            await c.expectThrows(
                "移除不存在的远程抛 commandFailed",
                { try await repo.removeRemote(name: "upstream") },
                matching: isCommandFailed
            )
        }
    }

    static func checkConflictResolution(_ c: Checker) async {
        await c.run("GitWrite conflict resolve/abort") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            try fixture.write("f.txt", "base\n")
            try await fixture.commitAll("base")
            try await fixture.gitChecked(["checkout", "-b", "other"])
            try fixture.write("f.txt", "other\n")
            try await fixture.commitAll("other")
            try await fixture.gitChecked(["checkout", "main"])
            try fixture.write("f.txt", "main\n")
            try await fixture.commitAll("main")
            _ = try await fixture.git(["merge", "other"])
            let repo = try await fixture.repository()
            let conflicted = try await repo.status()
            c.check("merge 后处于冲突状态", !conflicted.conflicts.isEmpty)
            let outcome = try await repo.resolveConflict(paths: ["f.txt"], side: .current)
            c.check("resolve current 成功", outcome.failures.isEmpty && outcome.resolved == ["f.txt"])
            let resolvedStatus = try await repo.status()
            c.check("resolve 后无 unmerged", resolvedStatus.conflicts.isEmpty)
            c.equal("resolve current 保留当前侧内容", try fixture.read("f.txt"), "main\n")
            try await repo.abortOperation()
            let afterAbort = try await repo.status()
            c.check("abort 后冲突清空", afterAbort.conflicts.isEmpty)
            c.equal("abort 恢复工作区", try fixture.read("f.txt"), "main\n")
            let state = await repo.operationState()
            c.check("abort 后回到 idle", state.isIdle)

            // modify/delete: keep the deleted side with git rm -f
            try fixture.write("d.txt", "base\n")
            try await fixture.commitAll("add d")
            try await fixture.gitChecked(["checkout", "-b", "delete-branch"])
            try fixture.delete("d.txt")
            try await fixture.commitAll("delete d")
            try await fixture.gitChecked(["checkout", "main"])
            try fixture.write("d.txt", "modified\n")
            try await fixture.commitAll("modify d")
            _ = try await fixture.git(["merge", "delete-branch"])
            let deleteOutcome = try await repo.resolveConflict(paths: ["d.txt"], side: .incoming)
            c.check("缺失侧选择删除成功", deleteOutcome.failures.isEmpty)
            let deleteStatus = try await repo.status()
            c.check("删除侧 resolve 后无冲突", deleteStatus.conflicts.isEmpty)
            c.check("删除侧选择删除后文件不存在", !FileManager.default.fileExists(
                atPath: fixture.url.appendingPathComponent("d.txt").path
            ))
            try await repo.abortOperation()
        }
    }

    static func checkMainBranchMergeGuard(_ c: Checker) async {
        await c.run("GitWrite main branch merge guard") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            try fixture.write("file.txt", "base\n")
            try await fixture.commitAll("base")
            try await fixture.gitChecked(["checkout", "-b", "feature"])
            try fixture.write("feature.txt", "feature\n")
            try await fixture.commitAll("feature")
            let session = try await RepoSession(repository: try await fixture.repository())
            await c.expectThrows(
                "合并前当前分支变化会被拒绝",
                { _ = try await session.merge(branch: "main", expectedCurrentBranch: "main") },
                matching: { error in
                    if case GitError.invalidOutput(_, let detail) = error {
                        return detail.contains("当前分支已切换")
                    }
                    return false
                }
            )
        }
    }

    static func checkBatchMergeContinuesAfterFailure(_ c: Checker) async {
        await c.run("GitWrite batch merge continues after failure") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            try fixture.write("conflict.txt", "base\n")
            try fixture.write("clean.txt", "base\n")
            try await fixture.commitAll("base")
            let baseOID = try await output(fixture, ["rev-parse", "HEAD"])

            // Conflict branch edits conflict.txt.
            try await fixture.gitChecked(["checkout", "-b", "conflict"])
            try fixture.write("conflict.txt", "branch\n")
            try await fixture.commitAll("conflict branch change")
            let conflictOID = try await output(fixture, ["rev-parse", "conflict"])

            // Clean branches only touch unrelated files.
            try await fixture.gitChecked(["checkout", "main"])
            try await fixture.gitChecked(["branch", "clean-one", baseOID])
            try await fixture.gitChecked(["branch", "clean-two", baseOID])

            // Main changes conflict.txt so merging into conflict fails, while
            // both clean branches merge cleanly.
            try fixture.write("conflict.txt", "main\n")
            try fixture.write("main-only.txt", "main\n")
            try await fixture.commitAll("main change")

            let session = try await RepoSession(repository: try await fixture.repository())

            // 1) Non-current branch conflict: temporary worktree merge aborts,
            // reports a readable conflict error, and the next target still runs.
            do {
                _ = try await session.mergeIntoBranch(source: "main", target: "conflict")
                c.check("冲突分支合并应失败", false)
            } catch {
                let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                c.check("冲突失败提示包含原因", text.contains("合并失败") && text.contains("存在合并冲突"))
                c.check("冲突失败提示包含文件", text.contains("conflict.txt"))
                c.check("临时合并冲突提示已自动中止", text.contains("已自动中止"))
            }
            let conflictAfterFailure = try await output(fixture, ["rev-parse", "conflict"])
            c.equal("失败分支保持原提交", conflictAfterFailure, conflictOID)

            _ = try await session.mergeIntoBranch(source: "main", target: "clean-one")
            let cleanAfter = try await output(fixture, ["rev-parse", "clean-one"])
            let mainOID = try await output(fixture, ["rev-parse", "main"])
            c.equal("前一个失败后后续分支仍继续合并", cleanAfter, mainOID)
            let cleanMainFile = try await output(fixture, ["show", "clean-one:main-only.txt"])
            c.equal("后续分支包含主分支文件", cleanMainFile, "main")

            // 2) Current-branch conflict leaves a merge in progress; a later
            // non-current batch target still merges normally.
            try await fixture.gitChecked(["checkout", "conflict"])
            do {
                _ = try await session.merge(branch: "main", expectedCurrentBranch: "conflict")
                c.check("当前分支冲突合并应失败", false)
            } catch {
                let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                c.check("当前分支冲突提示可读", text.contains("合并失败") && text.contains("存在合并冲突"))
            }
            _ = try await session.mergeIntoBranch(source: "main", target: "clean-two")
            let cleanTwoOID = try await output(fixture, ["rev-parse", "clean-two"])
            c.equal("当前分支冲突后其他分支仍继续合并", cleanTwoOID, mainOID)
            _ = try? await session.abortOperation()
        }
    }

    static func checkPullTargets(_ c: Checker) async {
        await c.run("GitWrite pull target resolution") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            try fixture.write("f.txt", "one\n")
            try await fixture.commitAll("base")
            _ = try await fixture.gitChecked(["config", "branch.main.remote", "upstream"])
            _ = try await fixture.gitChecked(["config", "branch.main.merge", "refs/heads/mainline"])
            let repo = try await fixture.repository()
            let target = try await repo.resolvePullTarget(for: "main")
            c.equal("解析 remote", target.remote, "upstream")
            c.equal("解析不同名 remoteBranch", target.remoteBranch, "mainline")
            c.equal("解析 localBranch", target.localBranch, "main")
            _ = try await fixture.gitChecked(["config", "--unset", "branch.main.merge"])
            await c.expectThrows(
                "remote 存在但 merge 缺失明确报错",
                { _ = try await repo.resolvePullTarget(for: "main") },
                matching: { error in
                    if case GitError.invalidOutput(_, let detail) = error {
                        return detail.contains("上游配置不完整")
                    }
                    return false
                }
            )
        }
    }

    // MARK: Synchronisation against a local bare remote

    static func checkDivergedPullAndStrategy(_ c: Checker) async {
        await c.run("GitWrite diverged pull") {
            let fixture = try await GitFixture.make()
            let scratch = fixture.url.deletingLastPathComponent()
                .appendingPathComponent("diverged-\(UUID().uuidString)", isDirectory: true)
            defer {
                cleanup(fixture)
                try? FileManager.default.removeItem(at: scratch)
            }
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let repo = try await fixture.repository()
            try fixture.write("file.txt", "base\n")
            try await fixture.commitAll("base")

            let bareURL = scratch.appendingPathComponent("remote.git", isDirectory: true)
            _ = try await fixture.executor.runChecked(["init", "--bare", "-q", bareURL.path], in: scratch)
            _ = try await fixture.executor.runChecked(["symbolic-ref", "HEAD", "refs/heads/main"], in: bareURL)
            try await repo.addRemote(name: "origin", url: bareURL.path)
            try await repo.push(setUpstream: true)

            let cloneURL = scratch.appendingPathComponent("clone", isDirectory: true)
            _ = try await fixture.executor.runChecked(["clone", "-q", "-b", "main", bareURL.path, cloneURL.path], in: scratch)
            for (key, value) in [("user.name", "Knot Clone"), ("user.email", "clone@knot.local")] {
                _ = try await fixture.executor.runChecked(["config", key, value], in: cloneURL)
            }

            // Non-current branch diverged: push a base version, advance the
            // remote in the clone, then add a different local commit.
            try await repo.createBranch("feature", startPoint: "main", checkout: true)
            try fixture.write("feature.txt", "local1\n")
            try await fixture.commitAll("feature base")
            try await repo.push(setUpstream: true)
            try await repo.switchTo(branch: "main")

            _ = try await fixture.executor.runChecked(["fetch", "origin"], in: cloneURL)
            _ = try await fixture.executor.runChecked([
                "checkout", "-q", "-B", "feature", "origin/feature",
            ], in: cloneURL)
            try "remote\n".write(
                to: cloneURL.appendingPathComponent("feature-remote.txt"),
                atomically: true,
                encoding: .utf8
            )
            _ = try await fixture.executor.runChecked(["add", "-A"], in: cloneURL)
            _ = try await fixture.executor.runChecked(["commit", "-q", "-m", "remote feature"], in: cloneURL)
            _ = try await fixture.executor.runChecked(["push", "origin", "feature"], in: cloneURL)

            _ = try await fixture.gitChecked(["switch", "feature"])
            try fixture.write("feature-local.txt", "local2\n")
            try await fixture.commitAll("local feature")
            let aheadOID = try await output(fixture, ["rev-parse", "feature"])
            _ = try await fixture.gitChecked(["switch", "main"])

            await c.expectThrows(
                "分叉的非当前分支拉取明确报分叉",
                { try await repo.fastForwardToUpstream(branch: "feature") },
                matching: { error in
                    if case GitError.invalidOutput(_, let detail) = error {
                        return detail.contains("已分叉")
                    }
                    return false
                }
            )
            let featureAfterFailedPull = try await output(fixture, ["rev-parse", "feature"])
            c.equal(
                "分叉失败不改写本地分支",
                featureAfterFailedPull,
                aheadOID
            )

            // Local-ahead-only branch: pull must be a harmless no-op.
            try await repo.createBranch("ahead-only", startPoint: "main", checkout: false)
            try await repo.push(branch: "ahead-only")
            _ = try await fixture.gitChecked(["switch", "ahead-only"])
            try fixture.write("ahead.txt", "ahead\n")
            try await fixture.commitAll("ahead local")
            let aheadOnlyOID = try await output(fixture, ["rev-parse", "ahead-only"])
            _ = try await fixture.gitChecked(["switch", "main"])
            try await repo.fastForwardToUpstream(branch: "ahead-only")
            let aheadOnlyAfterPull = try await output(fixture, ["rev-parse", "ahead-only"])
            c.equal(
                "本地领先时拉取保持本地提交",
                aheadOnlyAfterPull,
                aheadOnlyOID
            )

            // 本地新建且远端不存在的分支：pull / fastForwardToUpstream 应安全跳过，不报缺 tracking 错误。
            try await repo.createBranch("local-only", startPoint: "main", checkout: true)
            try fixture.write("local-only.txt", "local only\n")
            try await fixture.commitAll("local only")
            let localOnlyHead = try await output(fixture, ["rev-parse", "local-only"])
            try await repo.pull(autostash: false, strategy: .merge)
            let localOnlyAfterPull = try await output(fixture, ["rev-parse", "local-only"])
            c.equal(
                "本地未推送分支 pull 不报错且保持 HEAD",
                localOnlyAfterPull,
                localOnlyHead
            )
            try await repo.fastForwardToUpstream(branch: "local-only")
            let localOnlyAfterFastForward = try await output(fixture, ["rev-parse", "local-only"])
            c.equal(
                "本地未推送分支 fastForward 不报错且保持 HEAD",
                localOnlyAfterFastForward,
                localOnlyHead
            )
            _ = try await fixture.gitChecked(["switch", "main"])

            // Diverged current branch with --rebase strategy succeeds without
            // producing a merge commit and preserves both sides.
            try fixture.write("main-local.txt", "local\n")
            try await fixture.commitAll("local main")
            let localMainOID = try await output(fixture, ["rev-parse", "main"])
            _ = try await fixture.executor.runChecked(["switch", "main"], in: cloneURL)
            try "remote main\n".write(
                to: cloneURL.appendingPathComponent("main-remote.txt"),
                atomically: true,
                encoding: .utf8
            )
            _ = try await fixture.executor.runChecked(["add", "-A"], in: cloneURL)
            _ = try await fixture.executor.runChecked(["commit", "-q", "-m", "remote main"], in: cloneURL)
            _ = try await fixture.executor.runChecked(["push", "origin", "main"], in: cloneURL)

            try await repo.pull(autostash: false, strategy: .rebase)
            let rebasedMain = try await output(fixture, ["rev-parse", "main"])
            c.check("rebase 拉取后 HEAD 变化", rebasedMain != localMainOID)
            let subjects = try await output(fixture, ["log", "--format=%s", "-3"])
            c.check("rebase 保留本地提交", subjects.contains("local main"))
            c.check("rebase 包含远端提交", subjects.contains("remote main"))
            let mergeCount = try await output(fixture, ["rev-list", "--merges", "--count", "origin/main..main"])
            c.equal("rebase 不产生合并提交", mergeCount, "0")
        }
    }

    static func checkSynchronisation(_ c: Checker) async {
        await c.run("GitWrite sync push/fetch/pull") {
            let fixture = try await GitFixture.make()
            let scratch = fixture.url.deletingLastPathComponent()
                .appendingPathComponent("sync-\(UUID().uuidString)", isDirectory: true)
            defer {
                cleanup(fixture)
                try? FileManager.default.removeItem(at: scratch)
            }
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            let repo = try await fixture.repository()

            try fixture.write("file.txt", "one\n")
            try await fixture.commitAll("base")
            let baseOID = try await output(fixture, ["rev-parse", "HEAD"])

            // A local bare repository acts as "origin" (no network).
            let bareURL = scratch.appendingPathComponent("remote.git", isDirectory: true)
            _ = try await fixture.executor.runChecked(["init", "--bare", "-q", bareURL.path], in: scratch)
            _ = try await fixture.executor.runChecked(["symbolic-ref", "HEAD", "refs/heads/main"], in: bareURL)

            try await repo.addRemote(name: "origin", url: bareURL.path)
            try await repo.push(setUpstream: true)
            let upstream = try await output(fixture, ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"])
            let remoteOID = try await fixture.executor.output(["rev-parse", "refs/heads/main"], in: bareURL)
            c.equal("push --set-upstream 设置上游", upstream, "origin/main")
            c.equal("push 把提交写入远程", remoteOID, baseOID)

            // Remote deletion is explicit and protected main branches are rejected.
            try await repo.createBranch("remote-topic", startPoint: "main", checkout: false)
            try await repo.push(branch: "remote-topic")
            await c.expectThrows(
                "远端主分支禁止删除",
                { try await repo.deleteRemoteBranch("main", remote: "origin") },
                matching: isProtectedBranch
            )
            let remoteSession = try await RepoSession(repository: repo)
            _ = try await remoteSession.deleteRemoteBranch(remote: "origin", branch: "remote-topic")
            let remoteBranchNames = try await fixture.executor.output(
                ["for-each-ref", "--format=%(refname:short)", "refs/heads"],
                in: bareURL
            )
            c.check("deleteRemoteBranch 删除远端引用", !remoteBranchNames.contains("remote-topic"))

            // A remote-only branch can be materialised as a local tracking branch.
            try await repo.createBranch("remote-checkout", startPoint: "main", checkout: false)
            try await repo.push(branch: "remote-checkout")
            try await repo.deleteBranch("remote-checkout")
            try await repo.createTrackingBranch(
                localName: "remote-checkout-local",
                remoteRef: "origin/remote-checkout"
            )
            let trackingUpstream = try await output(
                fixture,
                ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"]
            )
            let localTrackingOID = try await output(fixture, ["rev-parse", "HEAD"])
            let remoteTrackingOID = try await output(fixture, ["rev-parse", "origin/remote-checkout"])
            c.equal("createTrackingBranch 设置 upstream", trackingUpstream, "origin/remote-checkout")
            c.equal("createTrackingBranch 指向远端提交", localTrackingOID, remoteTrackingOID)
            try await repo.switchTo(branch: "main")
            try await repo.deleteBranch("remote-checkout-local")
            try await repo.deleteRemoteBranch("remote-checkout", remote: "origin")

            // A second clone makes a new commit and pushes it.
            let cloneURL = scratch.appendingPathComponent("clone", isDirectory: true)
            _ = try await fixture.executor.runChecked(["clone", "-q", "-b", "main", bareURL.path, cloneURL.path], in: scratch)
            _ = try await fixture.executor.runChecked(["config", "user.name", "Knot Clone"], in: cloneURL)
            _ = try await fixture.executor.runChecked(["config", "user.email", "clone@knot.local"], in: cloneURL)
            try "two\n".write(to: cloneURL.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
            _ = try await fixture.executor.runChecked(["add", "-A"], in: cloneURL)
            _ = try await fixture.executor.runChecked(["commit", "-q", "-m", "from clone"], in: cloneURL)
            let cloneOID = try await fixture.executor.output(["rev-parse", "HEAD"], in: cloneURL)
            _ = try await fixture.executor.runChecked(["push", "origin", "main"], in: cloneURL)

            // fetch updates the remote-tracking branch only.
            let recorder = LineRecorder()
            try await repo.fetch(remote: "origin", progress: { recorder.append($0) })
            let fetchedOID = try await output(fixture, ["rev-parse", "origin/main"])
            let localAfterFetch = try await output(fixture, ["rev-parse", "main"])
            c.equal("fetch 更新 origin/main", fetchedOID, cloneOID)
            c.equal("fetch 不移动本地分支", localAfterFetch, baseOID)
            c.check("fetch 通过 progress 回调输出 stderr 行", !recorder.lines.isEmpty)

            // pull fast-forwards the current branch.
            try await repo.pull(progress: { recorder.append($0) })
            let pulledOID = try await output(fixture, ["rev-parse", "main"])
            c.equal("pull 快进本地分支", pulledOID, cloneOID)
            c.equal("pull 更新工作区", try fixture.read("file.txt"), "two\n")

            // force-with-lease can rewrite the remote after an amend.
            try await repo.commit(message: "amended local", amend: true)
            let amendedOID = try await output(fixture, ["rev-parse", "HEAD"])
            try await repo.push(forceWithLease: true, progress: { recorder.append($0) })
            let forcedRemote = try await fixture.executor.output(["rev-parse", "refs/heads/main"], in: bareURL)
            c.equal("force-with-lease 重写远程分支", forcedRemote, amendedOID)

            // Default fetch (--all --prune) still works.
            try await repo.fetch()
            let fetchedAgain = try await output(fixture, ["rev-parse", "origin/main"])
            c.equal("默认 fetch(--all --prune) 更新跟踪分支", fetchedAgain, amendedOID)

            // refs carries the same counts the sidebar displays after a quiet
            // periodic fetch: one local commit has not reached origin yet.
            try fixture.write("local-only.txt", "local\n")
            try await fixture.commitAll("local only")
            let trackedRefs = try await repo.refs()
            let mainRef = trackedRefs.first { $0.fullName == "refs/heads/main" }
            c.equal("refs 当前分支 ahead", mainRef?.ahead, 1)
            c.equal("refs 当前分支 behind", mainRef?.behind, 0)
        }
    }

    static func checkHTTPCredentialAskPass(_ c: Checker) async {
        await c.run("GitWrite HTTPS 凭据 askpass") {
            let executor = try await GitRepository.locateExecutor()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-askpass-test-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let host = "askpass-\(UUID().uuidString.lowercased()).invalid"
            let credential = GitHTTPCredential(
                username: "knot-user",
                password: "knot-token-value"
            )
            let result = try await executor.run(
                ["credential", "fill"],
                in: directory,
                options: GitRunOptions(
                    standardInput: Data("protocol=https\nhost=\(host)\n\n".utf8),
                    credential: credential
                )
            )
            c.equal("askpass credential fill 退出码", result.exitCode, 0)
            let output = result.stdoutString
            c.check("askpass 提供用户名", output.contains("username=knot-user"))
            c.check("askpass 提供令牌", output.contains("password=knot-token-value"))
        }
    }
}

// MARK: - Helpers

/// Records progress lines from a `@Sendable` callback.
private final class LineRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ line: String) {
        lock.lock()
        storage.append(line)
        lock.unlock()
    }

    var lines: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private extension GitWriteChecks {
    static func cleanup(_ fixture: GitFixture) {
        // Only remove the throwaway repository directory itself.
        try? FileManager.default.removeItem(at: fixture.url)
    }

    static func output(_ fixture: GitFixture, _ arguments: [String]) async throws -> String {
        let result = try await fixture.git(arguments)
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: result.stderrString
            )
        }
        // Do not trim spaces: porcelain status (" D file") is whitespace significant.
        return result.stdoutString.trimmingCharacters(in: .newlines)
    }

    static func exists(_ fixture: GitFixture, _ path: String) -> Bool {
        FileManager.default.fileExists(atPath: fixture.url.appendingPathComponent(path).path)
    }

    static func patchString(file: FileDiff, hunk: DiffHunk) throws -> String {
        String(decoding: try HunkPatchBuilder.patch(file: file, hunk: hunk), as: UTF8.self)
    }

    static func numberedLines(_ count: Int, overrides: [Int: String] = [:]) -> String {
        var text = ""
        for index in 1...count {
            text += (overrides[index] ?? "line\(index)") + "\n"
        }
        return text
    }

    static func branchNames(_ fixture: GitFixture) async throws -> [String] {
        let text = try await output(fixture, ["branch", "--format=%(refname:short)"])
        return text.isEmpty ? [] : text.split(separator: "\n").map(String.init)
    }

    static func tagList(_ fixture: GitFixture) async throws -> [String] {
        let text = try await output(fixture, ["tag", "-l"])
        return text.isEmpty ? [] : text.split(separator: "\n").map(String.init)
    }

    static func stashCount(_ stashList: String) -> Int {
        stashList.isEmpty ? 0 : stashList.split(separator: "\n").count
    }

    static func isProtectedBranch(_ error: Error) -> Bool {
        if case GitError.protectedBranch = error { return true }
        return false
    }

    static func isCommandFailed(_ error: Error) -> Bool {
        if case GitError.commandFailed = error { return true }
        return false
    }

    static func isInvalidOutput(_ error: Error) -> Bool {
        if case GitError.invalidOutput = error { return true }
        return false
    }

    // MARK: Unified diff parsing (test helper)

    static func parseDiffs(_ fixture: GitFixture, _ arguments: [String]) async throws -> [FileDiff] {
        parseText(try await output(fixture, arguments))
    }

    /// Parses `git diff` output into the public `FileDiff` model.
    static func parseText(_ text: String) -> [FileDiff] {
        var files: [FileDiff] = []
        var oldPath = ""
        var newPath = ""
        var kind: FileDiff.Kind = .text
        var hunks: [DiffHunk] = []

        var inFile = false
        var inHunk = false
        var header = ""
        var oldStart = 0
        var oldCount = 0
        var newStart = 0
        var newCount = 0
        var section = ""
        var lines: [DiffLine] = []
        var oldLine = 0
        var newLine = 0

        func flushHunk() {
            guard inHunk else { return }
            hunks.append(DiffHunk(
                header: header,
                oldStart: oldStart,
                oldCount: oldCount,
                newStart: newStart,
                newCount: newCount,
                section: section,
                lines: lines
            ))
            inHunk = false
            lines = []
        }

        func flushFile() {
            flushHunk()
            guard inFile else { return }
            files.append(FileDiff(oldPath: oldPath, newPath: newPath, kind: kind, hunks: hunks))
            inFile = false
            hunks = []
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)

            if line.hasPrefix("diff --git ") {
                flushFile()
                inFile = true
                kind = .text
                oldPath = ""
                newPath = ""
                continue
            }
            guard inFile else { continue }

            if line.hasPrefix("--- ") {
                oldPath = patchPath(String(line.dropFirst(4)))
                continue
            }
            if line.hasPrefix("+++ ") {
                newPath = patchPath(String(line.dropFirst(4)))
                continue
            }
            if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") {
                kind = .binary
                continue
            }
            if line.hasPrefix("@@") {
                flushHunk()
                let parsed = parseHunkHeader(line)
                header = parsed.header
                oldStart = parsed.oldStart
                oldCount = parsed.oldCount
                newStart = parsed.newStart
                newCount = parsed.newCount
                section = parsed.section
                inHunk = true
                oldLine = oldStart
                newLine = newStart
                continue
            }
            guard inHunk else { continue }
            if line.hasPrefix("\\") { continue }
            if line.isEmpty {
                lines.append(DiffLine(kind: .context, text: "", oldLineNumber: oldLine, newLineNumber: newLine))
                oldLine += 1
                newLine += 1
                continue
            }
            guard let prefix = line.first else { continue }
            let body = String(line.dropFirst())
            switch prefix {
            case " ":
                lines.append(DiffLine(kind: .context, text: body, oldLineNumber: oldLine, newLineNumber: newLine))
                oldLine += 1
                newLine += 1
            case "+":
                lines.append(DiffLine(kind: .addition, text: body, oldLineNumber: nil, newLineNumber: newLine))
                newLine += 1
            case "-":
                lines.append(DiffLine(kind: .deletion, text: body, oldLineNumber: oldLine, newLineNumber: nil))
                oldLine += 1
            default:
                break
            }
        }
        flushFile()
        return files
    }

    static func patchPath(_ raw: String) -> String {
        var path = raw
        if let tab = path.firstIndex(of: "\t") { path = String(path[..<tab]) }
        if path.hasPrefix("a/") || path.hasPrefix("b/") { path = String(path.dropFirst(2)) }
        return path
    }

    static func parseHunkHeader(_ line: String) -> (
        header: String, oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, section: String
    ) {
        var oldStart = 0
        var oldCount = 0
        var newStart = 0
        var newCount = 0
        var section = ""

        let rest = line.dropFirst(2)
        if let closing = rest.range(of: "@@") {
            let ranges = rest[..<closing.lowerBound]
            section = String(rest[closing.upperBound...]).trimmingCharacters(in: .whitespaces)
            for token in ranges.split(separator: " ") {
                if token.hasPrefix("-") {
                    let parsed = parseRange(token.dropFirst())
                    oldStart = parsed.0
                    oldCount = parsed.1
                } else if token.hasPrefix("+") {
                    let parsed = parseRange(token.dropFirst())
                    newStart = parsed.0
                    newCount = parsed.1
                }
            }
        }
        return (line, oldStart, oldCount, newStart, newCount, section)
    }

    static func parseRange(_ token: Substring) -> (Int, Int) {
        let parts = token.split(separator: ",", omittingEmptySubsequences: false)
        let start = parts.first.flatMap { Int($0) } ?? 0
        let count = parts.count > 1 ? (Int(parts[1]) ?? 1) : 1
        return (start, count)
    }
}
