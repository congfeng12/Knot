import Foundation
import GitKit

/// Checks for discovering project repositories inside a parent folder selected
/// in the repository picker, including nested worktrees up to ten levels deep.
public enum RepositoryScannerChecks {
    public static func run(_ c: Checker) async {
        await c.run("RepositoryDirectoryScanner") {
            let fileManager = FileManager.default
            let root = fileManager.temporaryDirectory
                .appendingPathComponent("knot-fixture-scan-\(UUID().uuidString)", isDirectory: true)
            defer { try? fileManager.removeItem(at: root) }
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

            func makeDirectory(_ name: String) throws -> URL {
                let url = root.appendingPathComponent(name, isDirectory: true)
                try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
                return url
            }

            func markRepository(at url: URL, fileMarker: Bool = false) throws {
                let marker = url.appendingPathComponent(".git")
                if fileMarker {
                    try "gitdir: ../../.git/worktrees/\(url.lastPathComponent)\n".write(
                        to: marker,
                        atomically: true,
                        encoding: .utf8
                    )
                } else {
                    try fileManager.createDirectory(at: marker, withIntermediateDirectories: true)
                }
            }

            let alpha = try makeDirectory("alpha")
            try markRepository(at: alpha)
            let beta = try makeDirectory("beta")
            try markRepository(at: beta, fileMarker: true)
            let zeta = try makeDirectory("zeta")
            try markRepository(at: zeta)
            _ = try makeDirectory("plain")
            let hidden = try makeDirectory(".hidden-repo")
            try markRepository(at: hidden)
            try "notes\n".write(
                to: root.appendingPathComponent("README.md"),
                atomically: true,
                encoding: .utf8
            )
            let alias = root.appendingPathComponent("zz-alias", isDirectory: true)
            try fileManager.createSymbolicLink(at: alias, withDestinationURL: alpha)

            let repositories = try RepositoryDirectoryScanner.repositorySubdirectories(in: root)
            c.equal(
                "父目录只返回包含 .git 的子目录并按名称排序",
                repositories.map(\.lastPathComponent),
                ["alpha", "beta", "zeta"]
            )
            c.check("忽略普通子目录", !repositories.contains { $0.lastPathComponent == "plain" })
            c.check("忽略隐藏子目录", !repositories.contains { $0.lastPathComponent.hasPrefix(".") })
            c.check("忽略普通文件", !repositories.contains { $0.lastPathComponent == "README.md" })
            c.check("包含 .git 文件的工作树/子模块标记", repositories.contains { $0.lastPathComponent == "beta" })
            c.equal("指向同一仓库的符号链接只保留第一个", repositories.filter { $0.lastPathComponent.hasPrefix("zz-") }.count, 0)

            let empty = try makeDirectory("empty")
            c.equal("没有仓库子目录时返回空数组", try RepositoryDirectoryScanner.repositorySubdirectories(in: empty).count, 0)

            let missing = root.appendingPathComponent("missing", isDirectory: true)
            do {
                _ = try RepositoryDirectoryScanner.repositorySubdirectories(in: missing)
                c.check("列出不存在的父目录应抛错", false)
            } catch {
                c.check("列出不存在的父目录抛出底层错误", true)
            }

            let parentFile = root.appendingPathComponent("parent-file")
            try "not a folder\n".write(to: parentFile, atomically: true, encoding: .utf8)
            do {
                _ = try RepositoryDirectoryScanner.repositorySubdirectories(in: parentFile)
                c.check("父路径不是目录时应抛错", false)
            } catch {
                c.check("父路径不是目录时抛出底层错误", true)
            }

            let nestedRoot = try makeDirectory("nested-root")
            func makeNestedDirectory(_ components: [String]) throws -> URL {
                let url = components.reduce(nestedRoot) {
                    $0.appendingPathComponent($1, isDirectory: true)
                }
                try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
                return url
            }
            func relativePath(_ url: URL) -> String {
                let base = nestedRoot.standardizedFileURL.path + "/"
                let path = url.standardizedFileURL.path
                return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
            }

            let fourthLevelWorktree = try makeNestedDirectory(["depth-four", "1", "2", "worktree"])
            try markRepository(at: fourthLevelWorktree, fileMarker: true)

            let tenthLevelRepository = try makeNestedDirectory([
                "depth-ten", "1", "2", "3", "4", "5", "6", "7", "8", "repo-at-ten"
            ])
            try markRepository(at: tenthLevelRepository)

            let eleventhLevelRepository = try makeNestedDirectory([
                "depth-eleven", "1", "2", "3", "4", "5", "6", "7", "8", "9", "repo-at-eleven"
            ])
            try markRepository(at: eleventhLevelRepository)

            let stopRepository = try makeNestedDirectory(["stoprepo"])
            try markRepository(at: stopRepository)
            let nestedInsideRepository = try makeNestedDirectory(["stoprepo", "nested-repo"])
            try markRepository(at: nestedInsideRepository)
            let hiddenNestedRepository = try makeNestedDirectory(["depth-four", ".hidden", "repo"])
            try markRepository(at: hiddenNestedRepository)

            let nestedRepositories = try RepositoryDirectoryScanner.repositorySubdirectories(in: nestedRoot)
            c.equal(
                "递归扫描最多 10 层并按目录逐层排序，含第 4 层 worktree",
                nestedRepositories.map(relativePath),
                [
                    "depth-four/1/2/worktree",
                    "depth-ten/1/2/3/4/5/6/7/8/repo-at-ten",
                    "stoprepo"
                ]
            )
            c.check(
                "第 11 层仓库不加载",
                !nestedRepositories.contains { $0.lastPathComponent == "repo-at-eleven" }
            )
            c.check(
                "发现仓库后不再向下扫描其内部目录",
                !nestedRepositories.contains { $0.lastPathComponent == "nested-repo" }
            )
            c.check(
                "嵌套隐藏目录中的仓库不加载",
                !nestedRepositories.contains { $0.lastPathComponent == "repo" }
            )

            let limitedDepthRepositories = try RepositoryDirectoryScanner.repositorySubdirectories(
                in: nestedRoot,
                maximumDepth: 3
            )
            c.equal(
                "显式深度限制 3 不包含第 4 层 worktree",
                limitedDepthRepositories.map(relativePath),
                ["stoprepo"]
            )
        }

        await c.run("RepositoryDirectoryScanner unborn containers") {
            let fileManager = FileManager.default
            let root = fileManager.temporaryDirectory
                .appendingPathComponent("knot-fixture-unborn-\(UUID().uuidString)", isDirectory: true)
            defer { try? fileManager.removeItem(at: root) }
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

            func makeDirectory(_ relativePath: String) throws -> URL {
                let url = relativePath.split(separator: "/").reduce(root) {
                    $0.appendingPathComponent(String($1), isDirectory: true)
                }
                try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
                return url
            }

            func markLegacyRepository(at url: URL) throws {
                try fileManager.createDirectory(
                    at: url.appendingPathComponent(".git", isDirectory: true),
                    withIntermediateDirectories: true
                )
            }

            func makeUnbornRepository(at url: URL) throws {
                let gitDir = url.appendingPathComponent(".git", isDirectory: true)
                try fileManager.createDirectory(
                    at: gitDir.appendingPathComponent("refs/heads", isDirectory: true),
                    withIntermediateDirectories: true
                )
                try fileManager.createDirectory(
                    at: gitDir.appendingPathComponent("objects", isDirectory: true),
                    withIntermediateDirectories: true
                )
                try "ref: refs/heads/main\n".write(
                    to: gitDir.appendingPathComponent("HEAD"),
                    atomically: true,
                    encoding: .utf8
                )
            }

            let accidental = try makeDirectory("accidental")
            try makeUnbornRepository(at: accidental)
            let nested = accidental.appendingPathComponent("nested-repo", isDirectory: true)
            try fileManager.createDirectory(at: nested, withIntermediateDirectories: true)
            try markLegacyRepository(at: nested)

            let real = try makeDirectory("real-repo")
            let realGit = real.appendingPathComponent(".git", isDirectory: true)
            try fileManager.createDirectory(
                at: realGit.appendingPathComponent("refs/heads", isDirectory: true),
                withIntermediateDirectories: true
            )
            try "ref: refs/heads/main\n".write(
                to: realGit.appendingPathComponent("HEAD"),
                atomically: true,
                encoding: .utf8
            )
            try "0123456789012345678901234567890123456789\n".write(
                to: realGit.appendingPathComponent("refs/heads/main"),
                atomically: true,
                encoding: .utf8
            )
            let ignoredChild = real.appendingPathComponent("ignored-child", isDirectory: true)
            try fileManager.createDirectory(at: ignoredChild, withIntermediateDirectories: true)
            try markLegacyRepository(at: ignoredChild)

            c.equal(
                "识别仅 git init 的空仓库目录",
                RepositoryDirectoryScanner.isUnbornRepository(at: accidental),
                true
            )
            c.equal(
                "正常带提交的仓库不视为误创建",
                RepositoryDirectoryScanner.isUnbornRepository(at: real),
                false
            )
            c.equal(
                "缺少 HEAD 的旧式 .git 标记保持兼容",
                RepositoryDirectoryScanner.isUnbornRepository(at: nested),
                false
            )

            let repositories = try RepositoryDirectoryScanner.repositorySubdirectories(in: root)
            let base = root.standardizedFileURL.path + "/"
            func relative(_ url: URL) -> String {
                let path = url.standardizedFileURL.path
                return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
            }
            c.equal(
                "扫描跳过误创建的空仓库并继续发现子目录仓库",
                repositories.map(relative),
                ["accidental/nested-repo", "real-repo"]
            )
            c.check(
                "有效仓库内部不再继续下钻",
                !repositories.contains { $0.lastPathComponent == "ignored-child" }
            )

            let packed = try makeDirectory("packed-repo")
            let packedGit = packed.appendingPathComponent(".git", isDirectory: true)
            try fileManager.createDirectory(
                at: packedGit.appendingPathComponent("refs/heads", isDirectory: true),
                withIntermediateDirectories: true
            )
            try "ref: refs/heads/main\n".write(
                to: packedGit.appendingPathComponent("HEAD"),
                atomically: true,
                encoding: .utf8
            )
            try "0123456789012345678901234567890123456789 refs/heads/main\n".write(
                to: packedGit.appendingPathComponent("packed-refs"),
                atomically: true,
                encoding: .utf8
            )
            c.equal(
                "packed-refs 中存在提交引用的仓库不视为空仓库",
                RepositoryDirectoryScanner.isUnbornRepository(at: packed),
                false
            )

            let detached = try makeDirectory("detached-repo")
            let detachedGit = detached.appendingPathComponent(".git", isDirectory: true)
            try fileManager.createDirectory(at: detachedGit, withIntermediateDirectories: true)
            try "0123456789012345678901234567890123456789\n".write(
                to: detachedGit.appendingPathComponent("HEAD"),
                atomically: true,
                encoding: .utf8
            )
            c.equal(
                "detached HEAD 仓库不视为误创建",
                RepositoryDirectoryScanner.isUnbornRepository(at: detached),
                false
            )

            let worktree = try makeDirectory("linked-worktree")
            try "gitdir: ../real-repo/.git/worktrees/linked-worktree\n".write(
                to: worktree.appendingPathComponent(".git"),
                atomically: true,
                encoding: .utf8
            )
            c.equal(
                "linked worktree 的 .git 文件不视为空仓库",
                RepositoryDirectoryScanner.isUnbornRepository(at: worktree),
                false
            )
        }

        await checkNestedWorktree(c)
    }

    /// Creates a real linked worktree at the fourth level below a parent folder
    /// and verifies it is discovered and opened with the shared Git directory.
    private static func checkNestedWorktree(_ c: Checker) async {
        await c.run("RepositoryDirectoryScanner nested worktree") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            try fixture.write("README.md", "initial\n")
            try await fixture.commitAll("initial")
            let container = fixture.url.deletingLastPathComponent()
            let worktreeURL = container
                .appendingPathComponent("a", isDirectory: true)
                .appendingPathComponent("b", isDirectory: true)
                .appendingPathComponent("c", isDirectory: true)
                .appendingPathComponent("worktree", isDirectory: true)
            try FileManager.default.createDirectory(
                at: worktreeURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let mainRepository = try await fixture.repository()
            try await mainRepository.addWorktree(
                path: worktreeURL.path,
                branch: "feature/nested-worktree",
                createBranch: true,
                startPoint: "HEAD"
            )

            let discovered = try RepositoryDirectoryScanner.repositorySubdirectories(in: container)
            let base = container.standardizedFileURL.path + "/"
            let relative = discovered.map { url -> String in
                let path = url.standardizedFileURL.path
                return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
            }
            c.equal(
                "第 4 层真实 worktree 与主仓库都被发现",
                Set(relative),
                Set(["repo", "a/b/c/worktree"])
            )

            let opened = try await GitRepository.open(at: worktreeURL, executor: fixture.executor)
            c.equal(
                "第 4 层 worktree 打开后的根目录正确",
                opened.rootURL.resolvingSymlinksInPath().standardizedFileURL.path,
                worktreeURL.resolvingSymlinksInPath().standardizedFileURL.path
            )
            c.equal("第 4 层 worktree 识别为 linked", opened.isLinkedWorktree, true)
            c.equal(
                "第 4 层 worktree 共享主仓库 common dir",
                opened.commonGitDirectoryURL.resolvingSymlinksInPath().standardizedFileURL.path,
                mainRepository.commonGitDirectoryURL.resolvingSymlinksInPath().standardizedFileURL.path
            )
        }
    }
}
