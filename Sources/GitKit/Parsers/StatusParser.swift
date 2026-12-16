import Foundation

/// Parses the NUL-delimited output of
/// `git status --porcelain=v2 -z --branch --untracked-files=all`.
///
/// The parser is deliberately pure: it never spawns git and never touches the
/// filesystem, so it can be unit tested against captured command output.
public enum StatusParser {
    public static func parse(_ data: Data) throws -> StatusSnapshot {
        let output = String(decoding: data, as: UTF8.self)
        guard !output.isEmpty else { return .empty }

        var headline: String?
        var oid: String?
        var upstream: String?
        var ahead = 0
        var behind = 0
        var stashCount = 0
        var entries: [StatusEntry] = []

        // Under `-z` *every* record — including the `#` header records — is
        // terminated by a NUL byte, and paths are never quoted.
        let records = output.components(separatedBy: "\0")
        var index = 0
        while index < records.count {
            let record = records[index]
            index += 1
            guard !record.isEmpty else { continue }
            switch record.first {
            case "#":
                apply(
                    header: record,
                    headline: &headline,
                    oid: &oid,
                    upstream: &upstream,
                    ahead: &ahead,
                    behind: &behind,
                    stashCount: &stashCount
                )
            case "1":
                entries.append(try parseOrdinary(record))
            case "2":
                // Rename/copy records are followed by one extra NUL record that
                // holds the original (source) path verbatim.
                guard index < records.count else {
                    throw GitError.invalidOutput(command: "status", detail: "重命名记录后缺少原路径：\(record)")
                }
                let originalPath = records[index]
                index += 1
                entries.append(try parseRenamed(record, originalPath: originalPath))
            case "u":
                entries.append(try parseUnmerged(record))
            case "?":
                entries.append(try parseUntracked(record, kind: .untracked))
            case "!":
                entries.append(try parseUntracked(record, kind: .ignored))
            default:
                // Unknown record kinds are ignored so a newer git cannot break
                // the whole status view.
                continue
            }
        }

        let branch = BranchInfo(
            headline: headline,
            oid: oid,
            upstream: upstream,
            ahead: ahead,
            behind: behind
        )
        return StatusSnapshot(branch: branch, entries: entries, stashCount: stashCount)
    }

    // MARK: - Headers

    private static func apply(
        header record: String,
        headline: inout String?,
        oid: inout String?,
        upstream: inout String?,
        ahead: inout Int,
        behind: inout Int,
        stashCount: inout Int
    ) {
        let parts = record.components(separatedBy: " ")
        guard parts.count >= 3, parts[0] == "#" else { return }
        switch parts[1] {
        case "branch.oid":
            let value = parts[2]
            oid = (value == "(initial)") ? nil : value
        case "branch.head":
            headline = parts[2]
        case "branch.upstream":
            let value = parts[2]
            upstream = value.isEmpty ? nil : value
        case "branch.ab":
            if parts.count >= 4 {
                // Tokens look like "+3" / "-2"; `Int` accepts the explicit sign.
                ahead = max(0, Int(parts[2]) ?? 0)
                let raw = Int(parts[3]) ?? 0
                // `abs(Int.min)` traps; git never reports that value, but
                // parser input is untrusted.
                behind = raw == Int.min ? Int.max : max(0, abs(raw))
            }
        case "stash":
            if parts.count >= 3 {
                stashCount = max(0, Int(parts[2]) ?? 0)
            }
        default:
            break
        }
    }

    // MARK: - Entry records

    /// Parses the two-character `XY` status field.
    private static func statusPair(_ token: String) throws -> (Character, Character) {
        let characters = Array(token)
        guard characters.count == 2 else {
            throw GitError.invalidOutput(command: "status", detail: "非法的 XY 状态字段：\(token)")
        }
        return (characters[0], characters[1])
    }

    private static func parseOrdinary(_ record: String) throws -> StatusEntry {
        // 1 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <path>
        // Split exactly at the first eight separators. `components` would
        // normalize runs of spaces and corrupt paths such as "a  b".
        guard let parts = splitFields(record, count: 8) else {
            throw GitError.invalidOutput(command: "status", detail: "普通变更记录字段不足：\(record)")
        }
        let (indexStatus, workTreeStatus) = try statusPair(parts[1])
        let path = parts[8]
        guard !path.isEmpty else {
            throw GitError.invalidOutput(command: "status", detail: "普通变更记录缺少路径：\(record)")
        }
        return StatusEntry(
            path: path,
            originalPath: nil,
            kind: .ordinary,
            indexStatus: indexStatus,
            workTreeStatus: workTreeStatus
        )
    }

    private static func parseRenamed(_ record: String, originalPath: String) throws -> StatusEntry {
        // 2 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <X><score> <path>
        guard let parts = splitFields(record, count: 9) else {
            throw GitError.invalidOutput(command: "status", detail: "重命名记录字段不足：\(record)")
        }
        let (indexStatus, workTreeStatus) = try statusPair(parts[1])
        let path = parts[9]
        guard !path.isEmpty else {
            throw GitError.invalidOutput(command: "status", detail: "重命名记录缺少路径：\(record)")
        }
        return StatusEntry(
            path: path,
            originalPath: originalPath.isEmpty ? nil : originalPath,
            kind: .renamed,
            indexStatus: indexStatus,
            workTreeStatus: workTreeStatus
        )
    }

    private static func parseUnmerged(_ record: String) throws -> StatusEntry {
        // u <XY> <sub> <m1> <m2> <m3> <mW> <h1> <h2> <h3> <path>
        guard let parts = splitFields(record, count: 10) else {
            throw GitError.invalidOutput(command: "status", detail: "冲突记录字段不足：\(record)")
        }
        let (indexStatus, workTreeStatus) = try statusPair(parts[1])
        let path = parts[10]
        guard !path.isEmpty else {
            throw GitError.invalidOutput(command: "status", detail: "冲突记录缺少路径：\(record)")
        }
        return StatusEntry(
            path: path,
            originalPath: nil,
            kind: .unmerged,
            indexStatus: indexStatus,
            workTreeStatus: workTreeStatus
        )
    }

    /// Splits a porcelain-v2 record at its first `count` single spaces.
    ///
    /// The final element is the path verbatim, including any leading or
    /// repeated spaces. `components(separatedBy:)` cannot be used here because
    /// it collapses empty components.
    private static func splitFields(_ record: String, count: Int) -> [String]? {
        var fields: [String] = []
        var cursor = record.startIndex
        for _ in 0..<count {
            guard cursor < record.endIndex,
                  let space = record[cursor...].firstIndex(of: " ") else {
                return nil
            }
            fields.append(String(record[cursor..<space]))
            cursor = record.index(after: space)
        }
        fields.append(String(record[cursor...]))
        return fields
    }

    private static func parseUntracked(_ record: String, kind: StatusEntry.Kind) throws -> StatusEntry {
        // "? <path>" / "! <path>"; the path itself may contain spaces.
        guard record.count > 2 else {
            throw GitError.invalidOutput(command: "status", detail: "未跟踪记录缺少路径：\(record)")
        }
        let path = String(record.dropFirst(2))
        guard !path.isEmpty else {
            throw GitError.invalidOutput(command: "status", detail: "未跟踪记录缺少路径：\(record)")
        }
        // Untracked and ignored entries have no index/work-tree modification, so
        // both status characters are the "unmodified" placeholder.
        return StatusEntry(
            path: path,
            originalPath: nil,
            kind: kind,
            indexStatus: ".",
            workTreeStatus: "."
        )
    }
}
