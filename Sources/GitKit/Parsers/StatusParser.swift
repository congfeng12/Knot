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
                apply(header: record, headline: &headline, oid: &oid, upstream: &upstream, ahead: &ahead, behind: &behind)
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
        // `stashCount` is filled in by `GitRepository.status()` which runs
        // `git stash list`; the pure parser reports zero.
        return StatusSnapshot(branch: branch, entries: entries, stashCount: 0)
    }

    // MARK: - Headers

    private static func apply(
        header record: String,
        headline: inout String?,
        oid: inout String?,
        upstream: inout String?,
        ahead: inout Int,
        behind: inout Int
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
                behind = max(0, abs(Int(parts[3]) ?? 0))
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
        let parts = record.components(separatedBy: " ")
        guard parts.count >= 9 else {
            throw GitError.invalidOutput(command: "status", detail: "普通变更记录字段不足：\(record)")
        }
        let (indexStatus, workTreeStatus) = try statusPair(parts[1])
        let path = parts[8...].joined(separator: " ")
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
        let parts = record.components(separatedBy: " ")
        guard parts.count >= 10 else {
            throw GitError.invalidOutput(command: "status", detail: "重命名记录字段不足：\(record)")
        }
        let (indexStatus, workTreeStatus) = try statusPair(parts[1])
        let path = parts[9...].joined(separator: " ")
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
        let parts = record.components(separatedBy: " ")
        guard parts.count >= 11 else {
            throw GitError.invalidOutput(command: "status", detail: "冲突记录字段不足：\(record)")
        }
        let (indexStatus, workTreeStatus) = try statusPair(parts[1])
        let path = parts[10...].joined(separator: " ")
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
