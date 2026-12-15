import Foundation

public extension GitRepository {
    /// Local branches whose history contains the commit. A commit can belong to
    /// more than one branch, so the detail sheet shows every match.
    func branchesContaining(commit oid: String) async throws -> [String] {
        guard Self.isCommitOID(oid) else { return [] }
        let raw = try await output([
            "branch", "--contains", oid, "--format=%(refname:short)"
        ])

        var seen = Set<String>()
        return raw
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// File-level statistics for one commit. `--first-parent` makes merges
    /// report the changes brought in from the merged branch, while `--root`
    /// keeps the initial commit from looking empty.
    func commitStatistics(oid: String) async throws -> CommitStatistics {
        guard Self.isCommitOID(oid) else {
            throw GitError.invalidOutput(command: "show", detail: "提交 ID 无效")
        }
        let raw = try await output([
            "show",
            "--format=",
            "--name-status",
            "-z",
            "--find-renames",
            "--first-parent",
            "--root",
            oid,
        ])
        let counts = NameStatusCounts.parse(raw)
        return CommitStatistics(
            addedFiles: counts.added,
            deletedFiles: counts.deleted,
            modifiedFiles: counts.modified
        )
    }

    private static func isCommitOID(_ value: String) -> Bool {
        (7...64).contains(value.count) && value.allSatisfy(\.isHexDigit)
    }
}
