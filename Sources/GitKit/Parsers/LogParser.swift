import Foundation

/// Parses the record/field-separated output of `git log`.
///
/// The command is expected to use `%x1e` as the record separator and `%x1f` as
/// the field separator so that subjects/bodies containing spaces, tabs or
/// newlines never need ad-hoc splitting. `decorations` are left empty here;
/// `GitRepository.log` fills them in from the ref list.
public enum LogParser {
    static let recordSeparator = "\u{1e}"
    static let fieldSeparator = "\u{1f}"
    static let fieldCount = 8

    public static func parse(_ data: Data) throws -> [Commit] {
        let output = String(decoding: data, as: UTF8.self)
        guard !output.isEmpty else { return [] }

        var commits: [Commit] = []
        for rawRecord in output.components(separatedBy: recordSeparator) {
            // Git appends a newline after each `%x1e`; trim record padding only.
            let record = rawRecord.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !record.isEmpty else { continue }
            commits.append(try parseRecord(record, command: "log"))
        }
        return commits
    }

    /// Parses the single record emitted by `git show -s <format>`.
    static func parseSingle(_ data: Data) throws -> Commit {
        try parseSingle(data, command: "show")
    }

    static func parseSingle(_ data: Data, command: String) throws -> Commit {
        let output = String(decoding: data, as: UTF8.self)
        let record = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !record.isEmpty else {
            throw GitError.invalidOutput(command: command, detail: "输出为空")
        }
        return try parseRecord(record, command: command)
    }

    // MARK: - Record parsing

    /// Field layout: `%H %h %P %an %ae %at %s %b`.
    static func parseRecord(_ record: String, command: String) throws -> Commit {
        let fields = record
            .split(separator: "\u{1f}", maxSplits: fieldCount - 1, omittingEmptySubsequences: false)
            .map(String.init)
        guard fields.count == fieldCount else {
            throw GitError.invalidOutput(
                command: command,
                detail: "字段数量异常（期望 \(fieldCount)，实际 \(fields.count)）：\(record.prefix(120))"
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
        let body = fields[7].trimmingCharacters(in: .newlines)

        return Commit(
            oid: oid,
            shortOID: shortOID,
            parents: parents,
            authorName: fields[3],
            authorEmail: fields[4],
            authorDate: Date(timeIntervalSince1970: timestamp),
            subject: fields[6],
            body: body,
            decorations: []
        )
    }
}
