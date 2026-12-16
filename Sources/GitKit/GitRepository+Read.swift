import Foundation

// Read-only repository queries: status, log, refs, remotes, stashes, diffs and
// commit details. Every query is a short-lived git child process; parsing is
// delegated to the pure parsers in `Parsers/`.

extension GitRepository {
    // MARK: - Status

    /// Parses `git status --porcelain=v2 -z --branch`.
    ///
    /// The stash count is not part of the porcelain v2 output, so a second
    /// `git stash list` invocation is used, as required by the model.
    public func status() async throws -> StatusSnapshot {
        let result = try await runChecked(
            ["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"]
        )
        let parsed = try StatusParser.parse(result.stdout)

        let stashListing = try await runChecked(["stash", "list", "--format=%gd"])
        let stashCount = stashListing.stdoutString
            .components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .count

        return StatusSnapshot(branch: parsed.branch, entries: parsed.entries, stashCount: stashCount)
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
        if let revision, !revision.isEmpty {
            // Walk only what this revision reaches (e.g. HEAD for the
            // "current branch only" filter).
            arguments.append(revision)
        } else if all {
            arguments.append("--all")
        }
        if let path, !path.isEmpty {
            arguments.append("--")
            arguments.append(path)
        }

        let result: GitProcessResult
        do {
            result = try await runChecked(arguments)
        } catch let error as GitError {
            // A freshly initialized repository has no commits yet; `git log`
            // exits non-zero, but an empty history is a perfectly valid state.
            if case .commandFailed(_, _, let message) = error,
               message.contains("does not have any commits yet") {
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
        var decorationsByOID: [String: [String]] = [:]
        for ref in loadedRefs {
            let label: String
            if ref.kind == .branch && ref.isHead {
                label = "HEAD -> \(ref.shortName)"
            } else {
                label = ref.shortName
            }
            decorationsByOID[ref.oid, default: []].append(label)
        }

        return commits.map { commit in
            var decorations = decorationsByOID[commit.oid] ?? []
            // Show the HEAD branch first, then keep the rest deterministic.
            decorations.sort { lhs, rhs in
                let leftIsHead = lhs.hasPrefix("HEAD -> ")
                let rightIsHead = rhs.hasPrefix("HEAD -> ")
                if leftIsHead != rightIsHead { return leftIsHead }
                return lhs < rhs
            }
            return Commit(
                oid: commit.oid,
                shortOID: commit.shortOID,
                parents: commit.parents,
                authorName: commit.authorName,
                authorEmail: commit.authorEmail,
                authorDate: commit.authorDate,
                subject: commit.subject,
                body: commit.body,
                decorations: decorations
            )
        }
    }

    // MARK: - Refs / remotes / stashes

    private static let refFormat =
        "%(refname)%00%(objectname)%00%(objecttype)%00%(upstream:short)%00%(HEAD)%00%(subject)%00%(upstream:track)%00%(*objectname)"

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

    /// Number of commits reachable from every ref — the same revision set
    /// `log(all: true)` walks, so it matches what History pages through.
    public func commitCount(
        revision: String? = nil,
        authorEmail: String? = nil,
        messageQuery: String? = nil
    ) async throws -> Int {
        let target = (revision?.isEmpty == false) ? revision ?? "--all" : "--all"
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
        arguments.append(target)
        let result = try await runChecked(arguments)
        return Int(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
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

    /// Diff of the work tree against the index (untracked files are not included;
    /// use `diffUntracked(file:)` for those).
    public func diffWorkingTree(path: String? = nil, contextLines: Int = 3) async throws -> [FileDiff] {
        var arguments = [
            "-c", "core.quotePath=false",
            "diff",
            "--no-color",
            "--no-ext-diff",
            "-U\(contextLines)",
        ]
        if let path, !path.isEmpty {
            arguments.append("--")
            arguments.append(path)
        }
        let result = try await runChecked(arguments)
        return try DiffParser.parse(result.stdout)
    }

    /// Diff of the index against HEAD (staged changes).
    public func diffStaged(path: String? = nil, contextLines: Int = 3) async throws -> [FileDiff] {
        var arguments = [
            "-c", "core.quotePath=false",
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
        let result = try await runChecked(arguments)
        return try DiffParser.parse(result.stdout)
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

        let primary = try await run(diffArguments)
        if primary.isSuccess {
            // This compares against the first parent (not a combined `--cc`
            // diff); genuine parse failures must surface instead of looking
            // like an empty diff.
            return try DiffParser.parse(primary.stdout)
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
        let result = try await runChecked(showArguments)
        return try DiffParser.parse(result.stdout)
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
