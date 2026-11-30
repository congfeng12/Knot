import Foundation

/// Parses `git stash list --format=%gd%x00%gs%x00%ct`.
///
/// One stash per line: `stash@{<index>}` NUL message NUL committer-timestamp.
public enum StashParser {
    public static func parse(_ data: Data) throws -> [StashEntry] {
        let output = String(decoding: data, as: UTF8.self)
        guard !output.isEmpty else { return [] }

        var entries: [StashEntry] = []
        for rawLine in output.components(separatedBy: "\n") {
            var line = rawLine
            if line.hasSuffix("\r") { line.removeLast() }
            guard !line.isEmpty else { continue }

            let fields = line.components(separatedBy: "\0")
            guard fields.count == 3, !fields[0].isEmpty else {
                throw GitError.invalidOutput(
                    command: "stash list",
                    detail: "字段数量异常（期望 3，实际 \(fields.count)）：\(line)"
                )
            }
            let reference = fields[0]
            guard let index = parseIndex(reference) else {
                throw GitError.invalidOutput(command: "stash list", detail: "无法解析 stash 索引：\(reference)")
            }
            let message = fields[1]
            let date = TimeInterval(fields[2]).map { Date(timeIntervalSince1970: $0) }
            entries.append(StashEntry(index: index, reference: reference, message: message, date: date))
        }
        return entries
    }

    /// Extracts `N` from `stash@{N}`.
    private static func parseIndex(_ reference: String) -> Int? {
        guard let open = reference.firstIndex(of: "{"),
              let close = reference.firstIndex(of: "}"),
              open < close else { return nil }
        return Int(reference[reference.index(after: open)..<close])
    }
}
