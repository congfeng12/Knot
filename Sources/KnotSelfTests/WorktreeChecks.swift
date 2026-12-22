import Foundation
import GitKit
import RepoKit

/// Self checks for Git worktree parsing, common git directory resolution,
/// worktree command guards and shared-directory watcher classification.
public enum WorktreeChecks {
    public static func run(_ c: Checker) async {
        let passedBefore = c.passed
        await checkParser(c)
        await checkCommonDirectory(c)
        await checkCreateAndOpen(c)
        await checkValidationAndErrors(c)
        await checkRemoveAndPrune(c)
        await checkStaleWorktreeRecovery(c)
        await checkSessionIntegration(c)
        await checkWatcherClassification(c)
        let failed = c.failures.filter { $0.group.hasPrefix("Worktree") }.count
        print("  WorktreeChecks: \(c.passed - passedBefore) 项通过，\(failed) 项失败")
    }
}

private extension WorktreeChecks {
    static func worktreePath(_ fixture: GitFixture, _ name: String) -> String {
        fixture.url.deletingLastPathComponent()
            .appendingPathComponent(name, isDirectory: true)
            .path
    }

    static func isInvalidOutput(_ error: Error) -> Bool {
        if case GitError.invalidOutput = error { return true }
        return false
    }

    static func isCommandFailed(_ error: Error) -> Bool {
        if case GitError.commandFailed = error { return true }
        return false
    }

    static func checkParser(_ c: Checker) async {
        await c.run("Worktree parser") {
            let zero = "worktree /tmp/Main Repo\0HEAD 1111111111111111111111111111111111111111\0branch refs/heads/feature/login\0\0worktree /tmp/wt ünïcode\0HEAD 2222222222222222222222222222222222222222\0detached\0locked in use by user\0prunable directory missing\0\0worktree /tmp/bare.git\0bare\0"
            let parsed = try WorktreeParser.parseZeroDelimited(zero)
            c.equal("零分隔解析记录数", parsed.count, 3)
            c.equal("第一条为主工作区", parsed[0].isMain, true)
            c.equal("分支去掉 refs/heads 前缀且保留斜杠", parsed[0].branchName, "feature/login")
            c.equal("HEAD OID 解析", parsed[0].headOID, "1111111111111111111111111111111111111111")
            c.equal("主工作区未锁定", parsed[0].isLocked, false)
            c.equal("第二条非主工作区", parsed[1].isMain, false)
            c.equal("分离 HEAD 无分支", parsed[1].branchName, nil)
            c.equal("detached 标记", parsed[1].isDetached, true)
            c.equal("Unicode/空格路径保留", parsed[1].path, "/tmp/wt ünïcode")
            c.equal("locked 原因保留", parsed[1].lockReason, "in use by user")
            c.equal("prunable 原因保留", parsed[1].pruneReason, "directory missing")
            c.equal("第三条 bare", parsed[2].isBare, true)
            c.equal("bare 标记", parsed[2].isBare, true)
            c.equal("bare 无分支", parsed[2].branchName, nil)
            c.equal("isRemovable 拒绝 main", parsed[0].isRemovable, false)
            c.equal("锁定/prunable 的 linked 不可移除", parsed[1].isRemovable, false)

            // CRLF line-delimited fallback must carry the same attributes.
            let lines = [
                "worktree /tmp/Main Repo",
                "HEAD 1111111111111111111111111111111111111111",
                "branch refs/heads/main",
                "",
                "worktree /tmp/wt space",
                "HEAD 2222222222222222222222222222222222222222",
                "detached",
                "locked reason text",
                "prunable missing path",
                "",
            ].joined(separator: "\r\n")
            let lineParsed = try WorktreeParser.parseLineDelimited(lines)
            c.equal("普通模式记录数", lineParsed.count, 2)
            c.equal("普通模式主工作区", lineParsed[0].isMain, true)
            c.equal("普通模式分支", lineParsed[0].branchName, "main")
            c.equal("普通模式权限原因", lineParsed[1].lockReason, "reason text")
            c.equal("普通模式 prune 原因", lineParsed[1].pruneReason, "missing path")
            c.equal("普通模式 detached", lineParsed[1].isDetached, true)

            c.equal("空输出返回空列表", try WorktreeParser.parseZeroDelimited("").count, 0)
            await c.expectThrows(
                "缺少 worktree 字段抛 invalidOutput",
                { try WorktreeParser.parseLineDelimited("HEAD abc\nbranch refs/heads/main\n") },
                matching: isInvalidOutput
            )
        }
    }

    static func checkCommonDirectory(_ c: Checker) async {
        await c.run("Worktree common dir") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            let mainRepo = try await fixture.repository()
            c.equal("主仓库非 linked", mainRepo.isLinkedWorktree, false)
            c.equal(
                "主仓库 common dir 等于 git dir",
                mainRepo.commonGitDirectoryURL.standardizedFileURL.path,
                mainRepo.gitDirectoryURL.standardizedFileURL.path
            )
            try await fixture.commitAll("initial")
            try fixture.write("sub/deep/file.txt", "hello\n")
            try await fixture.commitAll("nested file")

            // Opening from a subdirectory must still resolve the shared .git dir.
            let subURL = fixture.url.appendingPathComponent("sub/deep", isDirectory: true)
            let subRepo = try await GitRepository.open(at: subURL, executor: fixture.executor)
            c.equal("子目录打开 rootURL 仍是仓库根", subRepo.rootURL.standardizedFileURL.path, mainRepo.rootURL.standardizedFileURL.path)
            c.equal(
                "子目录打开 common dir 正确",
                subRepo.commonGitDirectoryURL.standardizedFileURL.path,
                mainRepo.commonGitDirectoryURL.standardizedFileURL.path
            )
            c.equal(
                "子目录打开 git dir 正确",
                subRepo.gitDirectoryURL.standardizedFileURL.path,
                mainRepo.gitDirectoryURL.standardizedFileURL.path
            )
            c.equal("子目录打开非 linked", subRepo.isLinkedWorktree, false)

            try await fixture.gitChecked(["branch", "feature/common"])
            let linkedPath = worktreePath(fixture, "wt-common")
            let created = try await mainRepo.addWorktree(
                path: linkedPath,
                branch: "feature/common",
                createBranch: false,
                startPoint: nil
            )
            c.equal("linked worktree 返回分支", created.branchName, "feature/common")
            let linkedRepo = try await GitRepository.open(
                at: URL(fileURLWithPath: linkedPath),
                executor: fixture.executor
            )
            c.equal("linked worktree 标记", linkedRepo.isLinkedWorktree, true)
            c.equal(
                "linked root 指向工作树目录",
                linkedRepo.rootURL.standardizedFileURL.path,
                URL(fileURLWithPath: linkedPath).standardizedFileURL.path
            )
            c.check(
                "linked git dir 独立于 common dir",
                linkedRepo.gitDirectoryURL.standardizedFileURL.path
                    != linkedRepo.commonGitDirectoryURL.standardizedFileURL.path
            )
            c.equal(
                "linked common dir 指向主 .git",
                linkedRepo.commonGitDirectoryURL.standardizedFileURL.path,
                mainRepo.commonGitDirectoryURL.standardizedFileURL.path
            )
            let linkedSubURL = URL(fileURLWithPath: linkedPath).appendingPathComponent("nested/dir", isDirectory: true)
            try FileManager.default.createDirectory(at: linkedSubURL, withIntermediateDirectories: true)
            let linkedFromSub = try await GitRepository.open(at: linkedSubURL, executor: fixture.executor)
            c.equal("linked 子目录打开 root 为 linked root", linkedFromSub.rootURL.standardizedFileURL.path, linkedRepo.rootURL.standardizedFileURL.path)
            c.equal(
                "linked 子目录打开 common dir 一致",
                linkedFromSub.commonGitDirectoryURL.standardizedFileURL.path,
                mainRepo.commonGitDirectoryURL.standardizedFileURL.path
            )
            c.equal("linked 子目录打开仍为 linked", linkedFromSub.isLinkedWorktree, true)

            let listed = try await mainRepo.listWorktrees()
            c.equal("列表包含主与 linked 两项", listed.count, 2)
            c.equal("第一项是主工作区", listed.first?.isMain, true)
            c.equal("linked 项分支正确", listed.first(where: { !$0.isMain })?.branchName, "feature/common")
            let checkoutPath = try await mainRepo.worktreeBranchCheckout(branch: "feature/common")
            c.equal(
                "worktreeBranchCheckout 复用解析器返回 linked 路径",
                checkoutPath.map { URL(fileURLWithPath: $0).standardizedFileURL.path },
                URL(fileURLWithPath: linkedPath).standardizedFileURL.path
            )
            let mainCheckoutPath = try await mainRepo.worktreeBranchCheckout(branch: "main")
            c.equal("主分支返回主工作路径", mainCheckoutPath, listed.first(where: \.isMain)?.path)
        }
    }

    static func checkCreateAndOpen(_ c: Checker) async {
        await c.run("Worktree create") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            try fixture.write("README.md", "base\n")
            try await fixture.commitAll("base")
            let repo = try await fixture.repository()
            let baseOID = try await repo.output(["rev-parse", "HEAD"])

            // Existing branch worktree.
            try await fixture.gitChecked(["branch", "feature/existing"])
            let existingPath = worktreePath(fixture, "wt-existing")
            let existingCreated = try await repo.addWorktree(
                path: existingPath,
                branch: "feature/existing",
                createBranch: false,
                startPoint: nil
            )
            c.equal("从现有分支创建 worktree 成功", existingCreated.branchName, "feature/existing")
            c.check("目标目录被创建", FileManager.default.fileExists(atPath: existingPath))

            // New branch worktree from explicit start point.
            let newPath = worktreePath(fixture, "wt-new")
            let newCreated = try await repo.addWorktree(
                path: newPath,
                branch: "feature/new worktree".replacingOccurrences(of: " ", with: "-"),
                createBranch: true,
                startPoint: "main"
            )
            c.equal("新建分支名正确", newCreated.branchName, "feature/new-worktree")
            let newOID = try await fixture.gitChecked(["rev-parse", "refs/heads/feature/new-worktree"])
            c.equal("新分支基于指定起点", newOID.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines), baseOID)
            let listed = try await repo.listWorktrees()
            c.equal("三个 worktree 均出现在列表", listed.count, 3)

            // Detached HEAD in an existing worktree is parsed correctly.
            let detachedPath = worktreePath(fixture, "wt-detached")
            try await fixture.gitChecked(["worktree", "add", "--detach", "--quiet", detachedPath, "HEAD"])
            let withDetached = try await repo.listWorktrees()
            let detached = withDetached.first(where: {
                URL(fileURLWithPath: $0.path).standardizedFileURL.path
                    == URL(fileURLWithPath: detachedPath).standardizedFileURL.path
            })
            c.equal("detached worktree 被解析", detached?.isDetached, true)
            c.equal("detached worktree 无分支名", detached?.branchName, nil)
        }
    }

    static func checkValidationAndErrors(_ c: Checker) async {
        await c.run("Worktree validation") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            try fixture.write("README.md", "base\n")
            try await fixture.commitAll("base")
            let repo = try await fixture.repository()
            try await fixture.gitChecked(["branch", "taken"])
            let takenPath = worktreePath(fixture, "wt-taken")
            try await repo.addWorktree(path: takenPath, branch: "taken", createBranch: false, startPoint: nil)

            let occupiedTarget = worktreePath(fixture, "wt-occupied")
            await c.expectThrows(
                "分支已在其他 worktree 检出时拒绝",
                { _ = try await repo.addWorktree(path: occupiedTarget, branch: "taken", createBranch: false, startPoint: nil) },
                matching: { error in
                    guard case GitError.invalidOutput(_, let detail) = error else { return false }
                    return detail.contains("已在工作树") && detail.contains(takenPath)
                }
            )
            c.check("拒绝后不产生目录", !FileManager.default.fileExists(atPath: occupiedTarget))

            let existingDirectory = worktreePath(fixture, "wt-existing-dir")
            try FileManager.default.createDirectory(atPath: existingDirectory, withIntermediateDirectories: true)
            let sentinel = URL(fileURLWithPath: existingDirectory).appendingPathComponent("keep.txt")
            try "keep".write(to: sentinel, atomically: true, encoding: .utf8)
            await c.expectThrows(
                "已存在非空目录拒绝覆盖",
                { _ = try await repo.addWorktree(path: existingDirectory, branch: "taken", createBranch: true, startPoint: "main") },
                matching: isInvalidOutput
            )
            c.equal(
                "拒绝后保留用户已有文件",
                try String(contentsOf: sentinel, encoding: .utf8),
                "keep"
            )

            let relativePath = "relative/wt"
            await c.expectThrows(
                "相对路径拒绝",
                { _ = try await repo.addWorktree(path: relativePath, branch: "taken", createBranch: true, startPoint: "main") },
                matching: isInvalidOutput
            )
            let rootPath = "/"
            await c.expectThrows(
                "根目录拒绝",
                { _ = try await repo.addWorktree(path: rootPath, branch: "taken", createBranch: true, startPoint: "main") },
                matching: isInvalidOutput
            )
            let nestedTarget = URL(fileURLWithPath: takenPath).appendingPathComponent("nested/wt").path
            await c.expectThrows(
                "目标位于现有工作树内部时拒绝",
                { _ = try await repo.addWorktree(path: nestedTarget, branch: "taken", createBranch: true, startPoint: "main") },
                matching: { error in
                    guard case GitError.invalidOutput(_, let detail) = error else { return false }
                    return detail.contains("内部")
                }
            )
            let ancestorTarget = fixture.url.deletingLastPathComponent().path
            await c.expectThrows(
                "目标为现有工作树父目录时拒绝",
                { _ = try await repo.addWorktree(path: ancestorTarget, branch: "taken", createBranch: true, startPoint: "main") },
                matching: { error in
                    guard case GitError.invalidOutput(_, let detail) = error else { return false }
                    return detail.contains("父目录")
                }
            )

            let injectionTarget = worktreePath(fixture, "wt-injection")
            await c.expectThrows(
                "startPoint 以 - 开头时拒绝",
                { _ = try await repo.addWorktree(path: injectionTarget, branch: "injected", createBranch: true, startPoint: "--force") },
                matching: isInvalidOutput
            )
            c.check("非法起点不创建目录", !FileManager.default.fileExists(atPath: injectionTarget))

            let invalidBranchTarget = worktreePath(fixture, "wt-invalid-branch")
            await c.expectThrows(
                "非法新分支名拒绝",
                { _ = try await repo.addWorktree(path: invalidBranchTarget, branch: "bad branch", createBranch: true, startPoint: "main") },
                matching: isInvalidOutput
            )
            c.check("非法分支不创建目录", !FileManager.default.fileExists(atPath: invalidBranchTarget))

            let missingStartTarget = worktreePath(fixture, "wt-missing-start")
            await c.expectThrows(
                "不存在的起点拒绝",
                { _ = try await repo.addWorktree(path: missingStartTarget, branch: "missing-start", createBranch: true, startPoint: "does-not-exist") },
                matching: isInvalidOutput
            )
            c.check("无效起点不创建目录", !FileManager.default.fileExists(atPath: missingStartTarget))

            let existingBranchTarget = worktreePath(fixture, "wt-existing-branch")
            await c.expectThrows(
                "新建分支时本地分支已存在拒绝",
                { _ = try await repo.addWorktree(path: existingBranchTarget, branch: "taken", createBranch: true, startPoint: "main") },
                matching: { error in
                    guard case GitError.invalidOutput(_, let detail) = error else { return false }
                    return detail.contains("本地分支已存在")
                }
            )
        }
    }

    static func checkRemoveAndPrune(_ c: Checker) async {
        await c.run("Worktree remove and prune") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            try fixture.write("README.md", "base\n")
            try await fixture.commitAll("base")
            let repo = try await fixture.repository()

            try await fixture.gitChecked(["branch", "clean-branch"])
            let cleanPath = worktreePath(fixture, "wt-clean")
            try await repo.addWorktree(path: cleanPath, branch: "clean-branch", createBranch: false, startPoint: nil)

            try await fixture.gitChecked(["branch", "dirty-branch"])
            let dirtyPath = worktreePath(fixture, "wt-dirty")
            try await repo.addWorktree(path: dirtyPath, branch: "dirty-branch", createBranch: false, startPoint: nil)
            let dirtyFile = URL(fileURLWithPath: dirtyPath).appendingPathComponent("untracked.txt")
            try "dirty".write(to: dirtyFile, atomically: true, encoding: .utf8)
            await c.expectThrows(
                "未跟踪文件的 worktree 拒绝移除",
                { try await repo.removeWorktree(path: dirtyPath) },
                matching: isCommandFailed
            )
            c.check("移除失败保留工作树目录", FileManager.default.fileExists(atPath: dirtyPath))
            let stillListed = try await repo.listWorktrees()
            c.check("移除失败保留工作树列表项", stillListed.contains { $0.path == URL(fileURLWithPath: dirtyPath).standardizedFileURL.path })
            try FileManager.default.removeItem(at: dirtyFile)

            await c.expectThrows(
                "主工作区拒绝移除",
                { try await repo.removeWorktree(path: fixture.url.path) },
                matching: isInvalidOutput
            )

            // Removing through a symlinked handle must still be rejected: the
            // handle's root resolves inside the target worktree.
            let linkURL = fixture.url.deletingLastPathComponent().appendingPathComponent("wt-clean-link")
            try FileManager.default.createSymbolicLink(
                at: linkURL,
                withDestinationURL: URL(fileURLWithPath: cleanPath, isDirectory: true)
            )
            let linkedHandle = GitRepository(
                executor: fixture.executor,
                rootURL: linkURL,
                gitDirectoryURL: repo.gitDirectoryURL,
                commonGitDirectoryURL: repo.commonGitDirectoryURL,
                isBare: false
            )
            await c.expectThrows(
                "符号链接句柄不能从待移除工作树内部执行移除",
                { try await linkedHandle.removeWorktree(path: cleanPath) },
                matching: { error in
                    guard case GitError.invalidOutput(_, let detail) = error else { return false }
                    return detail.contains("不能从待移除的工作树内部")
                }
            )

            try await repo.removeWorktree(path: cleanPath)
            c.check("干净 linked worktree 移除后目录删除", !FileManager.default.fileExists(atPath: cleanPath))
            let afterRemove = try await repo.listWorktrees()
            c.check("移除后列表不再包含目标", !afterRemove.contains { $0.path == URL(fileURLWithPath: cleanPath).standardizedFileURL.path })
            let branchStillExists = try await fixture.git(["rev-parse", "--verify", "refs/heads/clean-branch"])
            c.equal("移除 worktree 不删除分支", branchStillExists.exitCode, 0)

            // Locked worktree refuses removal with a readable message.
            try await fixture.gitChecked(["branch", "locked-branch"])
            let lockedPath = worktreePath(fixture, "wt-locked")
            try await repo.addWorktree(path: lockedPath, branch: "locked-branch", createBranch: false, startPoint: nil)
            try await fixture.gitChecked(["worktree", "lock", "--reason", "keep it", lockedPath])
            let lockedList = try await repo.listWorktrees()
            let locked = lockedList.first(where: { $0.path == URL(fileURLWithPath: lockedPath).standardizedFileURL.path })
            c.equal("锁定状态解析", locked?.isLocked, true)
            c.equal("锁定原因解析", locked?.lockReason, "keep it")
            c.equal("锁定 worktree 不可移除", locked?.isRemovable, false)
            await c.expectThrows(
                "锁定 worktree 拒绝移除",
                { try await repo.removeWorktree(path: lockedPath) },
                matching: { error in
                    guard case GitError.invalidOutput(_, let detail) = error else { return false }
                    return detail.contains("已锁定")
                }
            )
            c.check("锁定拒绝后目录保留", FileManager.default.fileExists(atPath: lockedPath))
            try await fixture.gitChecked(["worktree", "unlock", lockedPath])

            // Prune removes stale metadata but never valid directories.
            try await fixture.gitChecked(["branch", "pruned-branch"])
            let prunedPath = worktreePath(fixture, "wt-pruned")
            try await repo.addWorktree(path: prunedPath, branch: "pruned-branch", createBranch: false, startPoint: nil)
            try FileManager.default.removeItem(atPath: prunedPath)
            let beforePrune = try await repo.listWorktrees()
            let stale = beforePrune.first(where: {
                URL(fileURLWithPath: $0.path).lastPathComponent == "wt-pruned"
            })
            c.equal("目录缺失时标记 prunable", stale?.isPrunable, true)
            let afterPrune = try await repo.pruneWorktrees()
            c.check("prune 后移除失效记录", !afterPrune.contains {
                URL(fileURLWithPath: $0.path).lastPathComponent == "wt-pruned"
            })
            c.check("prune 保留有效 worktree 目录", FileManager.default.fileExists(atPath: lockedPath))

            // Clean up remaining linked worktrees so fixture teardown is clean.
            _ = try? await repo.removeWorktree(path: dirtyPath)
            _ = try? await repo.removeWorktree(path: lockedPath)
        }
    }

    static func checkStaleWorktreeRecovery(_ c: Checker) async {
        await c.run("Worktree stale checkout recovery") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            try fixture.write("README.md", "base\n")
            try await fixture.commitAll("base")
            let repo = try await fixture.repository()

            // 失效工作树目录被外部删除后仍留有 Git 元数据，不应再占用分支或阻止切换。
            try await fixture.gitChecked(["branch", "stale-checkout"])
            let staleCheckoutPath = worktreePath(fixture, "wt-stale-checkout")
            try await repo.addWorktree(
                path: staleCheckoutPath,
                branch: "stale-checkout",
                createBranch: false,
                startPoint: nil
            )
            try FileManager.default.removeItem(atPath: staleCheckoutPath)
            let afterDelete = try await repo.listWorktrees()
            let stale = afterDelete.first(where: { $0.branchName == "stale-checkout" })
            c.equal("缺失目录的工作树识别为失效", stale?.isMissingOnDisk, true)
            let occupied = try await repo.worktreeBranchCheckout(branch: "stale-checkout")
            c.equal("失效工作树不再报告分支占用", occupied, nil)
            try await repo.switchTo(branch: "stale-checkout")
            let current = try await repo.output(["branch", "--show-current"])
            c.equal(
                "存在失效工作树记录时仍可切换到分支",
                current.trimmingCharacters(in: .whitespacesAndNewlines),
                "stale-checkout"
            )
            let afterSwitch = try await repo.listWorktrees()
            let stalePath = URL(fileURLWithPath: staleCheckoutPath).standardizedFileURL.path
            c.check(
                "切换分支时自动清理失效工作树记录",
                afterSwitch.count == 1
                    && !afterSwitch.contains(where: {
                        $0.isPrunable || $0.path == stalePath
                    })
            )
            try await repo.switchTo(branch: "main")

            // 为被失效记录占用的已有分支重新创建工作树时，同样先清理失效元数据再创建。
            try await fixture.gitChecked(["branch", "stale-add"])
            let staleAddPath = worktreePath(fixture, "wt-stale-add")
            try await repo.addWorktree(
                path: staleAddPath,
                branch: "stale-add",
                createBranch: false,
                startPoint: nil
            )
            try FileManager.default.removeItem(atPath: staleAddPath)
            let newPath = worktreePath(fixture, "wt-stale-add-new")
            let recreated = try await repo.addWorktree(
                path: newPath,
                branch: "stale-add",
                createBranch: false,
                startPoint: nil
            )
            c.equal("为失效分支重新创建工作树成功", recreated.branchName, "stale-add")
            c.check("重新创建的工作树目录存在", FileManager.default.fileExists(atPath: newPath))
            _ = try? await repo.removeWorktree(path: newPath)

            // 被失效 worktree 记录占用的分支删除时应自动清理失效元数据后成功。
            try await fixture.gitChecked(["branch", "stale-delete"])
            let staleDeletePath = worktreePath(fixture, "wt-stale-delete")
            try await repo.addWorktree(
                path: staleDeletePath,
                branch: "stale-delete",
                createBranch: false,
                startPoint: nil
            )
            try FileManager.default.removeItem(atPath: staleDeletePath)
            try await repo.deleteBranch("stale-delete")
            let deletedBranch = try await fixture.git(["branch", "--list", "stale-delete"])
            c.equal(
                "失效 worktree 分支删除后分支不存在",
                deletedBranch.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines),
                ""
            )
            let afterDeleteList = try await repo.listWorktrees()
            c.check(
                "删除分支同步清理失效 worktree 记录",
                !afterDeleteList.contains(where: { $0.branchName == "stale-delete" || $0.isPrunable })
            )

            // 有效 worktree 占用的分支仍必须拒绝删除，避免破坏工作区。
            try await fixture.gitChecked(["branch", "active-delete"])
            let activeDeletePath = worktreePath(fixture, "wt-active-delete")
            try await repo.addWorktree(
                path: activeDeletePath,
                branch: "active-delete",
                createBranch: false,
                startPoint: nil
            )
            await c.expectThrows(
                "有效 worktree 占用的分支拒绝删除",
                { try await repo.deleteBranch("active-delete") },
                matching: isCommandFailed
            )
            let activeBranch = try await fixture.git(["branch", "--list", "active-delete"])
            c.check(
                "拒绝删除后分支仍存在",
                activeBranch.stdoutString.contains("active-delete")
            )
            c.check("拒绝删除后有效 worktree 仍在", FileManager.default.fileExists(atPath: activeDeletePath))
            _ = try? await repo.removeWorktree(path: activeDeletePath)
        }
    }

    static func checkSessionIntegration(_ c: Checker) async {
        await c.run("Worktree RepoSession") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            try fixture.write("README.md", "base\n")
            try await fixture.commitAll("base")
            let repo = try await fixture.repository()
            let session = try await RepoSession(repository: repo)
            let initial = try await session.listWorktrees()
            c.equal("session listWorktrees 返回主工作区", initial.count, 1)

            let path = worktreePath(fixture, "wt-session")
            let created = try await session.addWorktree(
                path: path,
                branch: "session-branch",
                createBranch: true,
                startPoint: "main"
            )
            c.equal("session addWorktree 返回条目", created.branchName, "session-branch")
            let afterCreate = try await session.listWorktrees()
            c.equal("session 创建后列表为两项", afterCreate.count, 2)
            try await session.removeWorktree(path: path)
            let afterRemove = try await session.listWorktrees()
            c.equal("session removeWorktree 后回到一项", afterRemove.count, 1)
            c.check("session 移除后目录删除", !FileManager.default.fileExists(atPath: path))
        }

        await c.run("Worktree empty repository") {
            let fixture = try await GitFixture.make()
            defer { cleanup(fixture) }
            let repo = try await fixture.repository()
            let path = worktreePath(fixture, "wt-unborn")
            await c.expectThrows(
                "空仓库不能从 HEAD 创建 worktree",
                { _ = try await repo.addWorktree(path: path, branch: "unborn-branch", createBranch: true, startPoint: "HEAD") },
                matching: { error in
                    guard case GitError.invalidOutput(_, let detail) = error else { return false }
                    return detail.contains("还没有提交") || detail.contains("HEAD 未创建")
                }
            )
            c.check("空仓库失败不创建目录", !FileManager.default.fileExists(atPath: path))
            await c.expectThrows(
                "空仓库现有分支模式拒绝不存在分支",
                { _ = try await repo.addWorktree(path: path, branch: "main", createBranch: false, startPoint: nil) },
                matching: isInvalidOutput
            )
            c.check("空仓库现有分支失败不创建目录", !FileManager.default.fileExists(atPath: path))
        }
    }

    static func checkWatcherClassification(_ c: Checker) async {
        await c.run("Worktree watcher classification") {
            let pathsForLinked = RepoWatchClassifier.effectiveWatchPaths(
                root: "/tmp/wt",
                gitDirectory: "/tmp/main/.git/worktrees/wt",
                commonGitDirectory: "/tmp/main/.git"
            )
            c.equal("linked watchPaths 去重掉 common 覆盖的 gitdir", pathsForLinked, ["/tmp/wt", "/tmp/main/.git"])
            let pathsForMain = RepoWatchClassifier.effectiveWatchPaths(
                root: "/tmp/main",
                gitDirectory: "/tmp/main/.git",
                commonGitDirectory: "/tmp/main/.git"
            )
            c.equal("main watchPaths 仅保留覆盖 .git 的根目录", pathsForMain, ["/tmp/main"])
            let pathsForMainSubdir = RepoWatchClassifier.effectiveWatchPaths(
                root: "/tmp/main/",
                gitDirectory: "/tmp/main/.git/",
                commonGitDirectory: "/tmp/main/.git/"
            )
            c.equal("main watchPaths 路径规范化并去重", pathsForMainSubdir, ["/tmp/main"])

            func classify(_ path: String, linked: Bool = true) -> RepoWatchClassification {
                if linked {
                    return RepoWatchClassifier.classify(
                        paths: [path],
                        worktreeRoot: "/tmp/wt",
                        gitDirectory: "/tmp/main/.git/worktrees/wt",
                        commonGitDirectory: "/tmp/main/.git"
                    )
                }
                return RepoWatchClassifier.classify(
                    paths: [path],
                    worktreeRoot: "/tmp/main",
                    gitDirectory: "/tmp/main/.git",
                    commonGitDirectory: "/tmp/main/.git"
                )
            }

            let linkedRefs = classify("/tmp/main/.git/refs/heads/main")
            c.equal("common refs 事件触发 gitChanged", linkedRefs.gitChanged, true)
            c.equal("common refs 不触发 worktreeChanged", linkedRefs.worktreeChanged, false)
            let packed = classify("/tmp/main/.git/packed-refs")
            c.equal("packed-refs 触发 gitChanged", packed.gitChanged, true)
            c.equal("objects 事件被忽略", classify("/tmp/main/.git/objects/aa/bb").gitChanged, false)
            c.equal("logs 事件被忽略", classify("/tmp/main/.git/logs/HEAD").gitChanged, false)
            c.equal("hooks 事件被忽略", classify("/tmp/main/.git/hooks/post-commit").gitChanged, false)
            c.equal("info 事件被忽略", classify("/tmp/main/.git/info/exclude").gitChanged, false)
            c.equal("modules 事件被忽略", classify("/tmp/main/.git/modules/sub/HEAD").gitChanged, false)
            c.equal("lfs 事件被忽略", classify("/tmp/main/.git/lfs/objects/x").gitChanged, false)
            c.equal("shallow 事件被忽略", classify("/tmp/main/.git/shallow").gitChanged, false)
            c.equal(".lock 事件被忽略", classify("/tmp/main/.git/refs/heads/main.lock").gitChanged, false)
            let tempMerge = classify("/tmp/main/.git/worktrees/knot-merge-ABC/HEAD")
            c.equal("临时 knot-merge worktree 事件被忽略", tempMerge.gitChanged, false)
            c.equal("临时 knot-merge 不触发列表刷新", tempMerge.worktreeListChanged, false)
            let worktreeMeta = classify("/tmp/main/.git/worktrees/other/HEAD")
            c.equal("worktree 元数据触发 gitChanged", worktreeMeta.gitChanged, true)
            c.equal("worktree 元数据触发列表刷新", worktreeMeta.worktreeListChanged, true)
            let linkedIndex = classify("/tmp/main/.git/worktrees/wt/index")
            c.equal("linked 自身 index 触发 gitChanged", linkedIndex.gitChanged, true)
            let workingFile = classify("/tmp/wt/Sources/App.swift")
            c.equal("工作区文件触发 worktreeChanged", workingFile.worktreeChanged, true)
            c.equal("工作区文件不触发 gitChanged", workingFile.gitChanged, false)
            let lockWorkingFile = classify("/tmp/wt/Gemfile.lock")
            c.equal("工作区 .lock 文件仍触发 worktreeChanged", lockWorkingFile.worktreeChanged, true)
            c.equal("工作区 .lock 文件不触发 gitChanged", lockWorkingFile.gitChanged, false)

            let mainIndex = classify("/tmp/main/.git/index", linked: false)
            c.equal("主仓库 index 事件触发 gitChanged", mainIndex.gitChanged, true)
            c.equal("主仓库 objects 事件被忽略", classify("/tmp/main/.git/objects/pack/p.pack", linked: false).gitChanged, false)
            c.equal("主仓库 logs 事件被忽略", classify("/tmp/main/.git/logs/HEAD", linked: false).gitChanged, false)
            c.equal("主仓库 .lock 事件被忽略", classify("/tmp/main/.git/index.lock", linked: false).gitChanged, false)
            c.equal(
                "主仓库 rebase-merge 事件触发 gitChanged",
                classify("/tmp/main/.git/rebase-merge/head-name", linked: false).gitChanged,
                true
            )
            c.equal(
                "主仓库 rebase-apply 事件触发 gitChanged",
                classify("/tmp/main/.git/rebase-apply/next", linked: false).gitChanged,
                true
            )
            c.equal(
                "主仓库 MERGE_HEAD 事件触发 gitChanged",
                classify("/tmp/main/.git/MERGE_HEAD", linked: false).gitChanged,
                true
            )
            let empty = RepoWatchClassifier.classify(
                paths: [],
                worktreeRoot: "/tmp/wt",
                gitDirectory: "/tmp/main/.git/worktrees/wt",
                commonGitDirectory: "/tmp/main/.git"
            )
            c.equal("空事件批次保守标记 gitChanged", empty.gitChanged, true)
            c.equal("空事件批次保守标记 worktreeChanged", empty.worktreeChanged, true)
        }
    }

    static func cleanup(_ fixture: GitFixture) {
        fixture.destroy()
    }
}
