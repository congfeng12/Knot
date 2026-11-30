import Foundation
import GitKit

/// Checks for the foundation layer: git discovery, process execution and repository opening.
public enum GitFoundationChecks {
    public static func run(_ c: Checker) async {
        await c.run("GitVersion") {
            let version = GitVersion(parsing: "git version 2.54.0 (Apple Git-157)")
            c.equal("major", version?.major, 2)
            c.equal("minor", version?.minor, 54)
            c.equal("patch", version?.patch, 0)
            c.check("无法解析时返回 nil", GitVersion(parsing: "not a version") == nil)
        }

        await c.run("GitExecutableLocator") {
            let located = await GitExecutableLocator.locateWorking()
            c.check("找到可运行的 git", located != nil)
            if let located {
                c.check("版本至少 2.20", located.version.major >= 2)
                print("  git: \(located.executor.executableURL.path) — \(located.version.raw)")
            }
        }

        await c.run("GitExecutor") {
            guard let located = await GitExecutableLocator.locateWorking() else {
                c.check("git 可用", false)
                return
            }
            let result = try await located.executor.run(["--version"], in: FileManager.default.temporaryDirectory)
            c.equal("退出码为 0", result.exitCode, 0)
            c.check("stdout 包含 git version", result.stdoutString.contains("git version"))
            c.check("stderr 为空", result.stderr.isEmpty)

            // Regression: stdin must be configured before Process.run().
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            let stdinResult = try await located.executor.run(
                ["hash-object", "--stdin"],
                in: fixture.url,
                options: GitRunOptions(standardInput: Data("hello knot\n".utf8))
            )
            c.equal("stdin 调用退出码为 0", stdinResult.exitCode, 0)
            c.check("stdin 内容被读取", stdinResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).count == 40)
        }

        await c.run("GitRepository") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }

            let repo = try await fixture.repository()
            c.check("打开仓库", FileManager.default.fileExists(atPath: repo.rootURL.path))
            c.equal("仓库名", repo.displayName, fixture.url.lastPathComponent)
            c.check("git 目录存在", FileManager.default.fileExists(atPath: repo.gitDirectoryURL.path))

            try fixture.write("hello.txt", "hello\n")
            try await fixture.commitAll("initial commit")
            let head = try await repo.output(["rev-parse", "HEAD"])
            c.check("首次提交后有 HEAD", head.count == 40)

            // Opening from a subdirectory resolves to the repository root.
            let nested = repo.rootURL.appendingPathComponent("Sources/Nested")
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            let reopened = try await GitRepository.open(at: nested, executor: fixture.executor)
            c.equal("子目录解析到根目录", reopened.rootURL.resolvingSymlinksInPath().path, repo.rootURL.resolvingSymlinksInPath().path)
        }

        await c.run("GitError") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            do {
                _ = try await GitRepository.open(at: fixture.url.appendingPathComponent("missing"), executor: fixture.executor)
                c.check("打开不存在的目录应抛错", false)
            } catch {
                c.check("抛出的错误可读", (error as? LocalizedError)?.errorDescription != nil)
            }
        }
    }
}
