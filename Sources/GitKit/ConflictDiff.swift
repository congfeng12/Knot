import Foundation

public extension GitRepository {
    /// Builds a standard unified diff for an unmerged path by comparing index
    /// stage 2 (ours) with stage 3 (theirs). `git diff -- <path>` emits a
    /// combined (`diff --cc`) diff for conflicts, which the regular parser
    /// intentionally drops; comparing the two blob versions directly also
    /// lets the caller hide unchanged context (`-U0`) and show only conflicts.
    ///
    /// Returns `nil` when the path has no unmerged stage 2/3 entries. An
    /// unresolved path whose sides are identical still returns an empty text
    /// diff so the UI can show "No differences" instead of "No file selected".
    func conflictDiff(path: String) async throws -> FileDiff? {
        guard !path.isEmpty else { return nil }
        let listing = try await runChecked([
            "--literal-pathspecs",
            "ls-files",
            "-u",
            "-z",
            "--",
            path,
        ])
        var oursOID: String?
        var theirsOID: String?
        for record in listing.stdout.split(separator: UInt8(0)) {
            let text = String(decoding: record, as: UTF8.self)
            guard let tab = text.firstIndex(of: "\t") else { continue }
            let recordPath = String(text[text.index(after: tab)...])
            guard recordPath == path else { continue }
            let metadata = text[..<tab].split(separator: " ", omittingEmptySubsequences: true)
            guard metadata.count >= 3,
                  let stage = Int(metadata[2]) else { continue }
            let oid = String(metadata[1])
            guard Self.isValidConflictObjectID(oid) else { continue }
            switch stage {
            case 2:
                oursOID = oid
            case 3:
                theirsOID = oid
            default:
                break
            }
        }
        guard oursOID != nil || theirsOID != nil else { return nil }

        let output: Data
        if let oursOID, let theirsOID {
            output = try await self.diffConflictBlobs(oursOID: oursOID, theirsOID: theirsOID, path: path)
        } else {
            output = try await self.diffConflictWithMissingSide(
                existingOID: oursOID ?? theirsOID ?? "",
                oursIsMissing: oursOID == nil,
                path: path
            )
        }

        let parsed = try DiffParser.parse(output)
        if let file = parsed.first {
            let kind = file.kind
            return FileDiff(
                oldPath: path,
                newPath: path,
                kind: kind,
                hunks: file.hunks,
                notice: kind == .binary ? "冲突两侧版本包含二进制内容，无法以文本方式比较" : nil
            )
        }
        return FileDiff(
            oldPath: path,
            newPath: path,
            kind: .text,
            hunks: [],
            notice: "冲突两侧内容相同"
        )
    }

    private static func isValidConflictObjectID(_ value: String) -> Bool {
        (7...64).contains(value.count) && value.allSatisfy(\.isHexDigit)
    }

    private func diffConflictBlobs(oursOID: String, theirsOID: String, path: String) async throws -> Data {
        let arguments = [
            "-c", "core.quotePath=false",
            "diff",
            "--no-color",
            "--no-ext-diff",
            "-U0",
            oursOID,
            theirsOID,
        ]
        let result = try await run(arguments)
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: result.stderrString
            )
        }
        return result.stdout
    }

    /// One side of a modify/delete or add/delete conflict may be absent from
    /// the index. Materialize the existing blob beside an empty file and use
    /// `git diff --no-index` so additions/deletions are still rendered.
    private func diffConflictWithMissingSide(
        existingOID: String,
        oursIsMissing: Bool,
        path: String
    ) async throws -> Data {
        let blob = try await runChecked(
            ["cat-file", "blob", existingOID],
            options: GitRunOptions(timeout: 30)
        )
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-conflict-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: container) }

        let existingURL = container.appendingPathComponent("existing")
        let emptyURL = container.appendingPathComponent("empty")
        try blob.stdout.write(to: existingURL)
        try Data().write(to: emptyURL)
        let oldURL = oursIsMissing ? emptyURL : existingURL
        let newURL = oursIsMissing ? existingURL : emptyURL

        let arguments = [
            "-c", "core.quotePath=false",
            "diff",
            "--no-index",
            "--no-color",
            "--no-ext-diff",
            "-U0",
            "--",
            oldURL.path,
            newURL.path,
        ]
        let result = try await run(arguments)
        // `git diff --no-index` exits 1 when the files differ, which is the
        // normal case here.
        guard result.exitCode == 0 || result.exitCode == 1 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: result.stderrString
            )
        }
        return result.stdout
    }
}
