import Foundation

/// Parses `git for-each-ref`.
///
/// Expected format (one ref per line):
/// `%(refname)%00%(objectname)%00%(objecttype)%00%(upstream:short)%00%(HEAD)%00%(subject)`
public enum RefParser {
    public static func parse(_ data: Data) throws -> [RefInfo] {
        let output = String(decoding: data, as: UTF8.self)
        guard !output.isEmpty else { return [] }

        var refs: [RefInfo] = []
        for rawLine in output.components(separatedBy: "\n") {
            var line = rawLine
            if line.hasSuffix("\r") { line.removeLast() }
            guard !line.isEmpty else { continue }

            let fields = line.components(separatedBy: "\0")
            guard fields.count == 6 || fields.count == 7 else {
                throw GitError.invalidOutput(
                    command: "for-each-ref",
                    detail: "字段数量异常（期望 6 或 7，实际 \(fields.count)）：\(line)"
                )
            }

            let fullName = fields[0]
            let objectID = fields[1]
            guard !fullName.isEmpty, !objectID.isEmpty else {
                throw GitError.invalidOutput(command: "for-each-ref", detail: "引用名称或 OID 为空：\(line)")
            }

            let kind: RefInfo.Kind
            let shortName: String
            if fullName.hasPrefix("refs/heads/") {
                kind = .branch
                shortName = String(fullName.dropFirst("refs/heads/".count))
            } else if fullName.hasPrefix("refs/remotes/") {
                kind = .remoteBranch
                shortName = String(fullName.dropFirst("refs/remotes/".count))
            } else if fullName.hasPrefix("refs/tags/") {
                kind = .tag
                shortName = String(fullName.dropFirst("refs/tags/".count))
            } else {
                kind = .other
                shortName = fullName
            }

            let upstream = fields[3].isEmpty ? nil : fields[3]
            // `%(HEAD)` renders "*" for the checked out ref and a space otherwise.
            let isHead = fields[4].trimmingCharacters(in: .whitespaces) == "*"
            let track = fields.count == 7 ? fields[6] : ""
            let ahead = trackCount(in: track, marker: "ahead ")
            let behind = trackCount(in: track, marker: "behind ")

            refs.append(
                RefInfo(
                    fullName: fullName,
                    shortName: shortName,
                    oid: objectID,
                    kind: kind,
                    upstream: upstream,
                    subject: fields[5],
                    isHead: isHead,
                    ahead: ahead,
                    behind: behind
                )
            )
        }
        return refs
    }

    /// Parses the `%(upstream:track)` display value, for example
    /// `[ahead 2, behind 3]`. A branch whose upstream disappeared renders
    /// `[gone]`; both counts then remain zero.
    private static func trackCount(in track: String, marker: String) -> Int {
        guard let range = track.range(of: marker) else { return 0 }
        let digits = track[range.upperBound...].prefix { $0.isNumber }
        return Int(digits) ?? 0
    }
}
