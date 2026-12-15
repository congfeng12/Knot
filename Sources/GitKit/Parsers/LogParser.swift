import Foundation

/// Parses the NUL-separated output of `git log` / `git show`.
///
/// Git commit messages cannot contain NUL bytes, so using NUL for both fields
/// and records avoids corrupting messages that happen to contain RS/US or
/// trailing blank lines. `git log -z` appends one extra NUL after each record;
/// empty fields (no parents, no body) produce consecutive NULs and are kept.
public enum LogParser {
    static let fieldSeparator: Character = "\0"
    static let fieldCount = 8

    public static func parse(_ data: Data) throws -> [Commit] {
        let output = String(decoding: data, as: UTF8.self)
        guard !output.isEmpty else { return [] }

        let parts = output.split(separator: fieldSeparator, omittingEmptySubsequences: false)
        var commits: [Commit] = []
        var index = 0
        while index + fieldCount <= parts.count {
            // An empty token at a record boundary is the extra NUL written by
            // `git log -z`; skip it. Empty fields inside a record (parents,
            // body) are consumed below because the slice is fixed-width.
            if parts[index].isEmpty {
                index += 1
                continue
            }
            let fields = parts[index..<(index + fieldCount)].map(String.init)
            commits.append(try makeCommit(fields, command: "log"))
            index += fieldCount
            if index < parts.count, parts[index].isEmpty {
                index += 1
            }
        }
        return commits
    }

    /// Parses the single record emitted by `git show -s <format>`.
    static func parseSingle(_ data: Data) throws -> Commit {
        try parseSingle(data, command: "show")
    }

    static func parseSingle(_ data: Data, command: String) throws -> Commit {
        let output = String(decoding: data, as: UTF8.self)
        // `git show` does not add a record terminator; drop only the final
        // newline that `--format` writes, never body content.
        let trimmed = output.hasSuffix("\n") ? String(output.dropLast()) : output
        let fields = trimmed
            .split(separator: fieldSeparator, maxSplits: fieldCount - 1, omittingEmptySubsequences: false)
            .map(String.init)
        guard fields.count == fieldCount else {
            throw GitError.invalidOutput(
                command: command,
                detail: "字段数量异常（期望 \(fieldCount)，实际 \(fields.count)）"
            )
        }
        return try makeCommit(fields, command: command)
    }

    // MARK: - Record parsing

    /// Field layout: `%H %h %P %an %ae %at %s %b`.
    static func makeCommit(_ fields: [String], command: String) throws -> Commit {
        guard fields.count == fieldCount else {
            throw GitError.invalidOutput(
                command: command,
                detail: "字段数量异常（期望 \(fieldCount)，实际 \(fields.count)）"
            )
        }

        let oid = fields[0]
        guard oid.count >= 7 else {
            throw GitError.invalidOutput(command: command, detail: "提交 OID 非法：\(oid)")
        }
        guard let timestamp = TimeInterval(fields[5]) else {
            throw GitError.invalidOutput(command: command, detail: "提交时间戳非法：\(fields[5])")
        }

        let parents = fields[2].isEmpty ? [] : fields[2].split(separator: " ").map(String.init)
        let shortOID = fields[1].isEmpty ? String(oid.prefix(7)) : fields[1]
        return Commit(
            oid: oid,
            shortOID: shortOID,
            parents: parents,
            authorName: fields[3],
            authorEmail: fields[4],
            authorDate: Date(timeIntervalSince1970: timestamp),
            subject: fields[6],
            body: fields[7],
            decorations: []
        )
    }
}
