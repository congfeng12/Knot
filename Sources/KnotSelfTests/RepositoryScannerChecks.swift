import Foundation
import GitKit

/// Checks for discovering all project repositories directly inside a parent
/// folder selected in the repository picker.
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

            let alpha = try makeDirectory("alpha")
            try fileManager.createDirectory(
                at: alpha.appendingPathComponent(".git", isDirectory: true),
                withIntermediateDirectories: true
            )
            let beta = try makeDirectory("beta")
            try "gitdir: ../.git/worktrees/beta\n".write(
                to: beta.appendingPathComponent(".git"),
                atomically: true,
                encoding: .utf8
            )
            let zeta = try makeDirectory("zeta")
            try fileManager.createDirectory(
                at: zeta.appendingPathComponent(".git", isDirectory: true),
                withIntermediateDirectories: true
            )
            _ = try makeDirectory("plain")
            let hidden = try makeDirectory(".hidden-repo")
            try fileManager.createDirectory(
                at: hidden.appendingPathComponent(".git", isDirectory: true),
                withIntermediateDirectories: true
            )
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
        }
    }
}
