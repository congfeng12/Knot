import Foundation

/// Parses `git worktree list --porcelain` in both NUL and line-delimited forms.
///
/// Git's `-z` format ends every field with a NUL byte and writes an additional
/// NUL between records, so a record boundary is an empty token. The classic
/// format ends a record with an empty line. Both forms share the same
/// record-field parser so optional attributes stay consistent.
public enum WorktreeParser {
    private static let worktreePrefix = "worktree "
    private static let headPrefix = "HEAD "
    private static let branchPrefix = "branch "
    private static let lockedPrefix = "locked"
    private static let prunablePrefix = "prunable"
    private static let headRefPrefix = "refs/heads/"

    /// Parses NUL-delimited output from `git worktree list --porcelain -z`.
    public static func parseZeroDelimited(_ output: String) throws -> [GitWorktree] {
        let tokens = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var records: [[String]] = []
        var current: [String] = []
        for token in tokens {
            if token.isEmpty {
                if !current.isEmpty {
                    records.append(current)
                    current = []
                }
                continue
            }
            current.append(token)
        }
        if !current.isEmpty {
            records.append(current)
        }
        return try buildWorktrees(from: records)
    }

    /// Parses line-delimited output from `git worktree list --porcelain`.
    public static func parseLineDelimited(_ output: String) throws -> [GitWorktree] {
        let normalized = output
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var records: [[String]] = []
        var current: [String] = []
        for line in lines {
            if line.isEmpty {
                if !current.isEmpty {
                    records.append(current)
                    current = []
                }
                continue
            }
            current.append(line)
        }
        if !current.isEmpty {
            records.append(current)
        }
        return try buildWorktrees(from: records)
    }

    private static func buildWorktrees(from records: [[String]]) throws -> [GitWorktree] {
        guard !records.isEmpty else { return [] }
        var result: [GitWorktree] = []
        result.reserveCapacity(records.count)
        for (index, fields) in records.enumerated() {
            var path: String?
            var headOID: String?
            var branchName: String?
            var isDetached = false
            var isBare = false
            var isLocked = false
            var lockReason: String?
            var isPrunable = false
            var pruneReason: String?

            for field in fields {
                if field.hasPrefix(worktreePrefix) {
                    let rawPath = String(field.dropFirst(worktreePrefix.count))
                    // Standardize lexically only. Resolving symlinks would
                    // rewrite missing (prunable) paths to another location.
                    path = URL(fileURLWithPath: rawPath).standardizedFileURL.path
                } else if field.hasPrefix(headPrefix) {
                    headOID = String(field.dropFirst(headPrefix.count))
                } else if field.hasPrefix(branchPrefix) {
                    let ref = String(field.dropFirst(branchPrefix.count))
                    if ref.hasPrefix(headRefPrefix) {
                        branchName = String(ref.dropFirst(headRefPrefix.count))
                    }
                } else if field == "detached" {
                    isDetached = true
                } else if field == "bare" {
                    isBare = true
                } else if field == lockedPrefix {
                    isLocked = true
                } else if field.hasPrefix("locked ") {
                    isLocked = true
                    lockReason = String(field.dropFirst("locked ".count))
                } else if field == prunablePrefix {
                    isPrunable = true
                } else if field.hasPrefix("prunable ") {
                    isPrunable = true
                    pruneReason = String(field.dropFirst("prunable ".count))
                }
            }

            guard let path, !path.isEmpty else {
                throw GitError.invalidOutput(
                    command: "worktree list",
                    detail: "第 \(index + 1) 个工作树记录缺少 worktree 路径"
                )
            }
            if isBare {
                branchName = nil
            }
            result.append(GitWorktree(
                path: path,
                headOID: headOID,
                branchName: branchName,
                isDetached: isDetached,
                isBare: isBare,
                isLocked: isLocked,
                lockReason: lockReason,
                isPrunable: isPrunable,
                pruneReason: pruneReason,
                isMain: index == 0
            ))
        }
        return result
    }
}
