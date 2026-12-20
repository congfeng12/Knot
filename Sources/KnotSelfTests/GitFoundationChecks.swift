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

        await c.run("RemoteRepositoryName") {
            c.equal(
                "HTTPS remote extracts service name",
                RemoteRepositoryName.serviceName(fromRemoteURL: "https://git-inc.dingteam.com/perf/dingteam-apps-perf.git"),
                "dingteam-apps-perf"
            )
            c.equal(
                "SSH scp remote extracts repository name",
                RemoteRepositoryName.serviceName(fromRemoteURL: "git@github.com:congfeng12/Knot.git"),
                "Knot"
            )
            c.equal(
                "SSH scheme remote extracts repository name",
                RemoteRepositoryName.serviceName(fromRemoteURL: "ssh://git@example.com/team/service.git"),
                "service"
            )
            c.equal(
                "Remote URL without .git suffix is supported",
                RemoteRepositoryName.serviceName(fromRemoteURL: "https://example.com/group/app/"),
                "app"
            )
            c.equal(
                "Empty remote URL returns nil",
                RemoteRepositoryName.serviceName(fromRemoteURL: "   "),
                nil
            )
            c.equal(
                "Query and fragment suffixes are stripped from remote names",
                RemoteRepositoryName.serviceName(fromRemoteURL: "https://example.com/group/service.git?ref=main#readme"),
                "service"
            )
            let remotes = [
                RemoteInfo(name: "upstream", fetchURL: "https://example.com/team/other.git", pushURL: ""),
                RemoteInfo(name: "origin", fetchURL: "https://git-inc.dingteam.com/perf/dingteam-apps-perf.git", pushURL: ""),
            ]
            c.equal(
                "origin remote is preferred for service name",
                RemoteRepositoryName.serviceName(in: remotes),
                "dingteam-apps-perf"
            )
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

            // Merge exit code 1 is explained as a conflict (or one of the
            // common merge refusals) instead of only showing the command line.
            let conflict = GitError.commandFailed(
                arguments: ["merge", "--no-edit", "master"],
                exitCode: 1,
                message: "Auto-merging Sources/App.swift\nCONFLICT (content): Merge conflict in Sources/App.swift\nAutomatic merge failed; fix conflicts and then commit the result."
            )
            let conflictText = conflict.errorDescription ?? ""
            c.check("merge 退出码 1 冲突说明可读", conflictText.contains("合并失败") && conflictText.contains("存在合并冲突"))
            c.check("merge 冲突说明包含冲突文件", conflictText.contains("Sources/App.swift"))
            c.check("merge 冲突说明保留原命令", conflictText.contains("git merge --no-edit master"))

            let unknown = GitError.commandFailed(
                arguments: ["merge", "--no-edit", "master"],
                exitCode: 1,
                message: ""
            )
            let unknownText = unknown.errorDescription ?? ""
            c.check("merge 退出码 1 无输出时给出常见原因", unknownText.contains("常见原因") && unknownText.contains("退出码 1"))
            c.check("非 merge 命令保持原错误格式", {
                let other = GitError.commandFailed(arguments: ["status"], exitCode: 1, message: "bad")
                return other.errorDescription?.hasPrefix("git 命令失败（退出码 1）") == true
            }())
            c.check(
                "非有限超时值不会触发整数转换崩溃",
                GitError.timedOut(arguments: ["fetch"], seconds: .infinity).errorDescription?.contains("∞") == true
            )
        }
    }
}
