import Foundation
import GitKit
import RepoKit

@main
struct KnotBenchmarks {
    static func main() async {
        if CommandLine.arguments.contains("--merge-review") {
            do {
                guard let index = CommandLine.arguments.firstIndex(of: "--merge-review"),
                      index + 3 < CommandLine.arguments.count else {
                    throw NSError(domain: "KnotBenchmarks", code: 1, userInfo: [NSLocalizedDescriptionKey: "usage: --merge-review <repo> <source> <target>"])
                }
                let args = CommandLine.arguments
                try await MergeReviewBench.run(
                    repositoryPath: args[index + 1],
                    source: args[index + 2],
                    target: args[index + 3]
                )
                return
            } catch {
                FileHandle.standardError.write(Data("merged review benchmark failed: \(error)\n".utf8))
                exit(1)
            }
        }
        let scale = value(for: "--scale") ?? "small"
        let commits: Int
        switch scale {
        case "medium": commits = 1_000
        case "large": commits = 5_000
        default: commits = 200
        }
        do {
            try await run(scale: scale, commitCount: commits)
        } catch {
            FileHandle.standardError.write(Data("benchmark failed: \(error)\n".utf8))
            exit(1)
        }
    }

    private static func value(for flag: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    private static func run(scale: String, commitCount: Int) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-benchmark-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let repository = try await GitRepository.initialize(at: root)
        var script = ""
        for index in 1...commitCount {
            let message = "benchmark commit \(index)\n"
            let messageBytes = message.utf8.count
            script += "commit refs/heads/main\n"
            script += "mark :\(index)\n"
            script += "committer Knot Benchmark <bench@knot.local> \(1_700_000_000 + index) +0000\n"
            script += "data \(messageBytes)\n\(message)"
            if index > 1 {
                script += "from :\(index - 1)\n"
            }
        }
        _ = try await repository.executor.runChecked(
            ["fast-import", "--quiet"],
            in: root,
            options: GitRunOptions(standardInput: Data(script.utf8))
        )
        _ = try await repository.executor.runChecked(["checkout", "-q", "main"], in: root)
        let fixturePath = root.path
        let repo = try await GitRepository.open(at: root)

        let start = Date()
        let session = try await RepoSession(repository: repo, commitLimit: 200)
        let initMs = Date().timeIntervalSince(start) * 1000
        print("{\"scenario\":\"open_\(scale)\",\"commits\":\(commitCount),\"avgMs\":\(String(format: "%.2f", initMs))}")

        let refreshStart = Date()
        _ = try await session.refresh()
        let refreshMs = Date().timeIntervalSince(refreshStart) * 1000
        print("{\"scenario\":\"refresh_\(scale)\",\"commits\":\(commitCount),\"avgMs\":\(String(format: "%.2f", refreshMs))}")

        let moreStart = Date()
        _ = try await session.loadMoreCommits(pageSize: 200)
        let moreMs = Date().timeIntervalSince(moreStart) * 1000
        print("{\"scenario\":\"load_more_\(scale)\",\"commits\":\(commitCount),\"avgMs\":\(String(format: "%.2f", moreMs))}")

        let summaryStart = Date()
        _ = try await session.repositorySummary()
        let summaryMs = Date().timeIntervalSince(summaryStart) * 1000
        print("{\"scenario\":\"repository_summary_\(scale)\",\"commits\":\(commitCount),\"avgMs\":\(String(format: "%.2f", summaryMs))}")

        print("{\"scenario\":\"fixture\",\"path\":\"\(fixturePath)\",\"note\":\"temporary repository removed on exit\"}")
    }
}
