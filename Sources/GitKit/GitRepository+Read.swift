import Foundation

// Read-only repository queries: status, log, refs, remotes, stashes, diffs and
// commit details. Every query is a short-lived git child process; parsing is
// delegated to the pure parsers in `Parsers/`.

extension GitRepository {
    // MARK: - Status

    /// Parses `git status --porcelain=v2 -z --branch`.
    ///
    /// Recent Git versions expose the stash count directly through
    /// `--show-stash`, avoiding a second `git stash list` process. Unknown
    /// option/older Git falls back to the legacy two-command form.
    public func status() async throws -> StatusSnapshot {
        do {
            let result = try await runChecked([
                "status", "--porcelain=v2", "-z", "--branch",
                "--show-stash", "--untracked-files=all",
            ])
            let parsed = try StatusParser.parse(result.stdout)
            return StatusSnapshot(
                branch: parsed.branch,
                entries: parsed.visibleEntries,
                stashCount: parsed.stashCount
            )
        } catch let error as GitError {
            guard case .commandFailed(_, _, let message) = error,
                  message.contains("unknown option")
                    || message.contains("usage:")
                    || message.contains("not a valid option") else {
                throw error
            }
        }
        let result = try await runChecked([
            "status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all",
        ])
        let parsed = try StatusParser.parse(result.stdout)
        let stashListing = try await runChecked(["stash", "list", "--format=%gd"])
        let stashCount = stashListing.stdoutString
            .components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .count
        return StatusSnapshot(
            branch: parsed.branch,
            entries: parsed.visibleEntries,
            stashCount: stashCount
        )
    }

    // MARK: - Log

    // NUL is not legal in a git commit message, so it is safe as both the
    // field separator and the record terminator (git appends one extra NUL
    // with `-z`). This keeps subjects/bodies containing RS/US intact.
    private static let logFormat = "%H%x00%h%x00%P%x00%an%x00%ae%x00%at%x00%s%x00%b%x00"

    /// Loads commits (`git log`), newest first. `decorations` are populated from refs.
    /// Tags are capped for decorations so a repository with thousands of tags
    /// does not pay to peel every tag object just to draw commit capsules.
    public func log(
        limit: Int = 300,
        skip: Int = 0,
        all: Bool = true,
        revision: String? = nil,
        revisionRoots: [String]? = nil,
        path: String? = nil,
        authorEmail: String? = nil,
        messageQuery: String? = nil,
        tagLimit: Int? = 10,
        knownRefs: [RefInfo]? = nil
    ) async throws -> [Commit] {
        var arguments = [
            "--literal-pathspecs",
            "log",
            "-z",
            "--date-order",
            "--no-color",
            "--no-show-signature",
            "--format=\(GitRepository.logFormat)",
        ]
        arguments.append("-n")
        arguments.append(String(max(0, limit)))
        if skip > 0 {
            arguments.append("--skip")
            arguments.append(String(skip))
        }
        if let authorEmail, !authorEmail.isEmpty {
            // Author names are user-controlled and may contain regex
            // metacharacters; the UI filters by the exact email identity.
            arguments.append("--fixed-strings")
            arguments.append("--author=\(authorEmail)")
        }
        if let messageQuery {
            let trimmed = messageQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                arguments.append("--fixed-strings")
                arguments.append("--regexp-ignore-case")
                arguments.append("--grep=\(trimmed)")
            }
        }
        var stdinInput: Data?
        if let revisionRoots, !revisionRoots.isEmpty {
            // Pinned roots must win over the legacy single-revision argument;
            // otherwise paging follows a moving HEAD instead of the anchor.
            if (path ?? "").isEmpty, revisionRoots.count > Self.stdinRootThreshold {
                arguments.append("--stdin")
                stdinInput = Data((revisionRoots.joined(separator: "\n") + "\n").utf8)
            } else {
                arguments.append(contentsOf: revisionRoots)
            }
        } else if let revision, !revision.isEmpty {
            // Walk only what this revision reaches (e.g. HEAD for a caller
            // that has not pinned roots).
            arguments.append(revision)
        } else if all {
            // Never use `--all`: it also walks refs/stash and custom refs.
            arguments.append(contentsOf: ["--branches", "--remotes", "--tags", "HEAD"])
        }
        if let path, !path.isEmpty {
            arguments.append("--")
            arguments.append(path)
        }

        let result: GitProcessResult
        do {
            let options = stdinInput.map { GitRunOptions(standardInput: $0) } ?? GitRunOptions()
            result = try await runChecked(arguments, options: options)
        } catch let error as GitError {
            // A freshly initialized repository has no commits yet; `git log`
            // exits non-zero (sometimes with an ambiguous-HEAD message from the
            // explicit --branches/--remotes/--tags form), which is a valid
            // empty history rather than an error.
            if case .commandFailed(_, _, let message) = error,
               message.contains("does not have any commits yet")
                || message.contains("ambiguous argument 'HEAD'") {
                return []
            }
            throw error
        }

        let commits = try LogParser.parse(result.stdout)
        guard !commits.isEmpty else { return [] }

        let loadedRefs: [RefInfo]
        if let knownRefs {
            loadedRefs = knownRefs
        } else {
            loadedRefs = try await refs(tagLimit: tagLimit)
        }
        return CommitDecorations.apply(commits: commits, refs: loadedRefs)
    }

    // MARK: - Refs / remotes / stashes

    private static let refFormat =
        "%(refname)%00%(objectname)%00%(objecttype)%00%(upstream:short)%00%(HEAD)%00%(subject)%00%(upstream:track)%00%(*objectname)"

    /// Combined metadata ref query: full branch/remote rows for the sidebar,
    /// lightweight rows for every ref (for History scope/roots), and either
    /// the newest `tagLimit` or all display tags. Avoids separate branch/tag
    /// and History scope scans during metadata refresh.
    public func metadataRefs(
        tagLimit: Int?
    ) async throws -> (refs: [RefInfo], historyEntries: [HistoryRefEntry], tagCount: Int) {
        async let branchRun = runChecked([
            "for-each-ref",
            "--format=\(Self.refFormat)",
            "refs/heads",
            "refs/remotes",
        ])
        async let lightRun = runChecked([
            "for-each-ref",
            "--format=%(refname)%00%(objectname)%00%(objecttype)%00%(*objectname)",
            "refs/heads",
            "refs/remotes",
            "refs/tags",
        ])
        async let tagRows = tagRefs(limit: tagLimit)
        let (branchResult, lightResult, tags) = try await (branchRun, lightRun, tagRows)
        let branches = try RefParser.parse(branchResult.stdout)
        var entries: [HistoryRefEntry] = []
        var tagCount = 0
        for raw in lightResult.stdoutString.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = raw.split(separator: "\u{0}", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 4 else { continue }
            if fields[0].hasPrefix("refs/tags/") { tagCount += 1 }
            entries.append(
                HistoryRefEntry(
                    name: fields[0],
                    oid: fields[1],
                    objectType: fields[2],
                    peeled: fields[3]
                )
            )
        }
        return (branches + tags, entries, tagCount)
    }

    /// Loads branches and remote branches, plus either the newest `tagLimit`
    /// tags or every tag when `tagLimit` is nil.
    ///
    /// Tags are fetched separately because `--count` must not truncate local
    /// branches. The tag list is sorted by creator date so the sidebar can
    /// show the newest ten without peeking into every tag object.
    public func refs(tagLimit: Int? = nil) async throws -> [RefInfo] {
        async let branchRefs = refs(matching: ["refs/heads", "refs/remotes"])
        async let tags = tagRefs(limit: tagLimit)
        return try await branchRefs + tags
    }

    /// All tags, or the newest `limit` tags, newest first.
    public func tagRefs(limit: Int? = nil) async throws -> [RefInfo] {
        var arguments = [
            "for-each-ref",
            "--sort=-creatordate",
            "--format=\(Self.refFormat)",
        ]
        if let limit {
            // `--count=0` means "no limit" to git, while callers expect zero
            // tags. Short-circuit instead of surprising them with every tag.
            guard limit > 0 else { return [] }
            arguments.append("--count=\(limit)")
        }
        arguments.append("refs/tags")
        let result = try await runChecked(arguments)
        return try RefParser.parse(result.stdout)
    }

    /// Number of commits reachable from the same explicit revision set History
    /// walks (never `--all`, which would include stash/custom refs).
    public func commitCount(
        revision: String? = nil,
        revisionRoots: [String]? = nil,
        authorEmail: String? = nil,
        messageQuery: String? = nil
    ) async throws -> Int {
        var arguments = ["rev-list", "--count"]
        if let authorEmail, !authorEmail.isEmpty {
            arguments.append("--fixed-strings")
            arguments.append("--author=\(authorEmail)")
        }
        if let messageQuery {
            let trimmed = messageQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                arguments.append("--fixed-strings")
                arguments.append("--regexp-ignore-case")
                arguments.append("--grep=\(trimmed)")
            }
        }
        var stdinInput: Data?
        if let revisionRoots, !revisionRoots.isEmpty {
            if revisionRoots.count > Self.stdinRootThreshold {
                arguments.append("--stdin")
                stdinInput = Data((revisionRoots.joined(separator: "\n") + "\n").utf8)
            } else {
                arguments.append(contentsOf: revisionRoots)
            }
        } else if let revision, !revision.isEmpty {
            arguments.append(revision)
        } else {
            arguments.append(contentsOf: ["--branches", "--remotes", "--tags", "HEAD"])
        }
        let options = stdinInput.map { GitRunOptions(standardInput: $0) } ?? GitRunOptions()
        let result = try await runChecked(arguments, options: options)
        return Int(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// Commits reachable from the current branch's upstream remote ref but not
    /// from local HEAD. Used by History to show and tag unpulled commits.
    public func unpulledCommitOIDs(upstream: String?, limit: Int = 50_000) async -> Set<String> {
        guard let upstream, !upstream.isEmpty,
              !upstream.hasPrefix("-"),
              upstream.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !Task.isCancelled, limit > 0 else {
            return []
        }
        let arguments = [
            "rev-list",
            "--max-count=\(limit)",
            upstream,
            "--not",
            "HEAD",
        ]
        guard let result = try? await run(arguments),
              result.exitCode == 0 else {
            return []
        }
        var oids = Set<String>()
        for line in result.stdoutString.split(separator: "\n", omittingEmptySubsequences: true) {
            let oid = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            if !oid.isEmpty { oids.insert(oid) }
        }
        return oids
    }

    /// Commits reachable from local branches but not from any remote-tracking
    /// branch. Used by History to mark local-only commits as unpushed.
    public func unpushedCommitOIDs(limit: Int = 50_000) async -> Set<String> {
        guard !Task.isCancelled, limit > 0 else { return [] }
        let arguments = [
            "rev-list",
            "--branches",
            "--not",
            "--remotes",
            "--max-count=\(limit)",
        ]
        guard let result = try? await run(arguments),
              result.exitCode == 0 else {
            return []
        }
        var resultSet = Set<String>()
        for line in result.stdoutString.split(separator: "\n", omittingEmptySubsequences: true) {
            let oid = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            if !oid.isEmpty { resultSet.insert(oid) }
        }
        return resultSet
    }

    /// Total number of tags. Reads only ref names, not tag subjects or peeled
    /// objects, so it stays cheap even in repositories with many tags.
    public func tagCount() async throws -> Int {
        let result = try await runChecked([
            "for-each-ref",
            "refs/tags",
            "--format=%(refname)",
        ])
        return result.stdoutString
            .components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .count
    }

    private func refs(matching patterns: [String]) async throws -> [RefInfo] {
        let result = try await runChecked(
            ["for-each-ref", "--format=\(Self.refFormat)"] + patterns
        )
        return try RefParser.parse(result.stdout)
    }

    /// Loads configured remotes.
    public func remotes() async throws -> [RemoteInfo] {
        let result = try await runChecked(["remote", "-v"])
        return try RemoteParser.parse(result.stdout)
    }

    /// Loads stash entries.
    public func stashes() async throws -> [StashEntry] {
        let result = try await runChecked(["stash", "list", "--format=%gd%x00%gs%x00%ct"])
        return try StashParser.parse(result.stdout)
    }

    // MARK: - Operation state

    /// Detects merge/rebase/cherry-pick/revert/bisect state by probing the git
    /// directory. Never throws: a missing directory simply means `.idle`.
    public func operationState() async -> OperationState {
        let fileManager = FileManager.default
        func exists(_ names: [String]) -> Bool {
            names.contains { name in
                fileManager.fileExists(atPath: gitDirectoryURL.appendingPathComponent(name).path)
            }
        }

        // Both `git am` and `git rebase` use rebase-apply; the marker file inside
// distinguishes an in-progress patch application from a rebase.
        if exists(["rebase-apply/applying"]) { return .applying }
        if exists(["rebase-merge", "rebase-apply"]) { return .rebasing }
        if exists(["MERGE_HEAD"]) { return .merging }
        if exists(["CHERRY_PICK_HEAD"]) { return .cherryPicking }
        if exists(["REVERT_HEAD"]) { return .reverting }
        if exists(["BISECT_LOG"]) { return .bisecting }
        return .idle
    }

    // MARK: - Diffs

    private func displayDiffOptions() -> GitRunOptions {
        GitRunOptions(
            maxOutputBytes: 8 * 1024 * 1024,
            outputLimitPolicy: .truncate
        )
    }

    private func parseDisplayDiffResult(
        _ result: GitProcessResult,
        arguments: [String]
    ) throws -> [FileDiff] {
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: arguments,
                exitCode: result.exitCode,
                message: result.stderrString
            )
        }
        let files = try DiffParser.parse(result.stdout, allowTruncatedTail: result.truncated)
        guard result.truncated else { return files }
        if files.isEmpty {
            return [
                FileDiff(
                    oldPath: "",
                    newPath: "",
                    kind: .text,
                    hunks: [],
                    notice: "Diff 过大，仅显示前一部分内容",
                    isTruncated: true
                ),
            ]
        }
        return files.enumerated().map { index, file in
            index == files.count - 1 ? file.markingTruncated() : file
        }
    }

    private func parseDisplayDiff(_ arguments: [String]) async throws -> [FileDiff] {
        let result = try await run(arguments, options: displayDiffOptions())
        return try parseDisplayDiffResult(result, arguments: arguments)
    }

    /// Diff of the work tree against the index (untracked files are not included;
    /// use `diffUntracked(file:)` for those).
    public func diffWorkingTree(path: String? = nil, contextLines: Int = 3) async throws -> [FileDiff] {
        var arguments = [
            "-c", "core.quotePath=false",
            "--literal-pathspecs",
            "diff",
            "--no-color",
            "--no-ext-diff",
            "-U\(contextLines)",
        ]
        if let path, !path.isEmpty {
            arguments.append("--")
            arguments.append(path)
        }
        return try await parseDisplayDiff(arguments)
    }

    /// Diff of the index against HEAD (staged changes).
    public func diffStaged(path: String? = nil, contextLines: Int = 3) async throws -> [FileDiff] {
        var arguments = [
            "-c", "core.quotePath=false",
            "--literal-pathspecs",
            "diff",
            "--cached",
            "--no-color",
            "--no-ext-diff",
            "-U\(contextLines)",
        ]
        if let path, !path.isEmpty {
            arguments.append("--")
            arguments.append(path)
        }
        return try await parseDisplayDiff(arguments)
    }

    /// Synthetic diff for an untracked file (git does not emit one itself).
    ///
    /// Files larger than 2 MiB or containing a NUL byte in their first 8 KiB are
    /// reported as binary without hunks. A missing path yields `nil`.
    public func diffUntracked(file path: String) async throws -> FileDiff? {
        let fileURL = try fileURL(forRelativePath: path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return nil
        }

        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        } catch {
            throw GitError.io("无法读取文件属性：\(fileURL.path)（\(error.localizedDescription)）")
        }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let binaryKind = FileDiff(
            oldPath: path,
            newPath: path,
            kind: .binary,
            hunks: [],
            notice: "文件超过 2 MiB，已跳过文本 diff"
        )
        if size > 2 * 1024 * 1024 { return binaryKind }

        // Do not follow symlinks: reading a link target can escape the
        // repository or loop. Show the link itself instead.
        if (attributes[.type] as? FileAttributeType) == .typeSymbolicLink {
            let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: fileURL.path)) ?? "?"
            let line = DiffLine(kind: .addition, text: "符号链接 → \(target)", newLineNumber: 1)
            let hunk = DiffHunk(
                header: "@@ -0,0 +1,1 @@",
                oldStart: 0,
                oldCount: 0,
                newStart: 1,
                newCount: 1,
                section: "",
                lines: [line]
            )
            return FileDiff(
                oldPath: path,
                newPath: path,
                kind: .text,
                hunks: [hunk],
                notice: "符号链接"
            )
        }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw GitError.io("无法读取文件：\(fileURL.path)（\(error.localizedDescription)）")
        }
        let binaryNUL = FileDiff(
            oldPath: path,
            newPath: path,
            kind: .binary,
            hunks: [],
            notice: "文件包含 NUL 字节，已跳过文本 diff"
        )
        if data.prefix(8 * 1024).contains(0) { return binaryNUL }

        guard let text = String(data: data, encoding: .utf8) else {
            return FileDiff(
                oldPath: path,
                newPath: path,
                kind: .binary,
                hunks: [],
                notice: "文件不是 UTF-8 文本，已跳过文本 diff"
            )
        }
        var rawLines = text.components(separatedBy: "\n")
        if rawLines.last?.isEmpty == true { rawLines.removeLast() }
        let lines = rawLines.enumerated().map { offset, rawLine -> DiffLine in
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            return DiffLine(kind: .addition, text: line, oldLineNumber: nil, newLineNumber: offset + 1)
        }
        let hunk = DiffHunk(
            header: "@@ -0,0 +1,\(lines.count) @@",
            oldStart: 0,
            oldCount: 0,
            newStart: 1,
            newCount: lines.count,
            section: "",
            lines: lines
        )
        return FileDiff(oldPath: path, newPath: path, kind: .untracked, hunks: [hunk])
    }

    /// Diff introduced by a single commit (works for root commits too).
    public func diff(commit oid: String, path: String? = nil, contextLines: Int = 3) async throws -> [FileDiff] {
        var diffArguments = [
            "-c", "core.quotePath=false",
            "--literal-pathspecs",
            "diff",
            "\(oid)^",
            oid,
            "--no-color",
            "--no-ext-diff",
            "-U\(contextLines)",
        ]
        if let path, !path.isEmpty {
            diffArguments.append("--")
            diffArguments.append(path)
        }

        let primary = try await run(diffArguments, options: displayDiffOptions())
        if primary.isSuccess {
            // This compares against the first parent (not a combined `--cc`
            // diff); genuine parse failures must surface instead of looking
            // like an empty diff.
            return try parseDisplayDiffResult(primary, arguments: diffArguments)
        }

        // Root commits have no parent, so `diff <oid>^ <oid>` fails; `show`
        // renders the whole tree as an addition instead.
        var showArguments = [
            "-c", "core.quotePath=false",
            "--literal-pathspecs",
            "show",
            "--no-color",
            "--no-ext-diff",
            "--format=",
            "-U\(contextLines)",
            oid,
        ]
        if let path, !path.isEmpty {
            showArguments.append("--")
            showArguments.append(path)
        }
        return try await parseDisplayDiff(showArguments)
    }

    /// Diff that a merge from `source` into `target` would introduce: the
    /// merge-base..source range. When the histories have no merge base, the
    /// direct target..source tree diff is returned and `hasMergeBase` is false.
    public func mergeReviewDiff(
        source: String,
        target: String,
        contextLines: Int = 3
    ) async throws -> MergeReviewDiff {
        let sourceOID = try await resolveCommitOID(source)
        let targetOID = try await resolveCommitOID(target)

        let baseResult = try await run(["merge-base", targetOID, sourceOID])
        let baseOID: String? = baseResult.exitCode == 0
            ? baseResult.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init)
            : nil
        let fromOID = baseOID ?? targetOID

        let diffArguments = [
            "-c", "core.quotePath=false",
            "diff",
            "--no-color",
            "--no-ext-diff",
            "-U\(contextLines)",
            fromOID,
            sourceOID,
        ]
        let files = try await parseDisplayDiff(diffArguments)

        var commitCount = 0
        let countArguments = baseOID.map { _ in ["rev-list", "--count", "\(fromOID)..\(sourceOID)"] }
            ?? ["rev-list", "--count", sourceOID, "^\(targetOID)"]
        let counted = try? await run(countArguments)
        if let counted, counted.exitCode == 0 {
            commitCount = Int(counted.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }

        return MergeReviewDiff(
            mergeBase: baseOID,
            sourceOID: sourceOID,
            targetOID: targetOID,
            files: files,
            commitCount: commitCount,
            hasMergeBase: baseOID != nil
        )
    }

    private func resolveCommitOID(_ reference: String) async throws -> String {
        let result = try await runChecked(["rev-parse", "--verify", "\(reference)^{commit}"])
        return result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Commit detail

    /// Full commit metadata (subject + body) for one commit.
    public func commitDetail(oid: String) async throws -> Commit {
        let format = "%H%x00%h%x00%P%x00%an%x00%ae%x00%at%x00%s%x00%b"
        let result = try await runChecked([
            "show", "-s", "--no-color", "--no-show-signature", "--format=\(format)", oid,
        ])
        return try LogParser.parseSingle(result.stdout, command: "show")
    }
}
