import Foundation

/// Metadata for a Git tag plus the local branch inferred for the tagged commit.
///
/// Annotated tags store their own tagger, timestamp and message. Lightweight
/// tags do not, so `tagger` / `taggedAt` stay `nil` and callers can show the
/// target commit's author and date as an explicitly labelled fallback.
public struct TagDetails: Sendable, Hashable {
    public let name: String
    public let isAnnotated: Bool
    /// Commit (or other peeled object) the tag ultimately points to.
    public let targetOID: String
    public let targetSubject: String?
    public let targetAuthor: BranchAuthor?
    public let targetDate: Date?
    /// Tagger recorded by an annotated tag. Always `nil` for lightweight tags.
    public let tagger: BranchAuthor?
    /// Tagger timestamp recorded by an annotated tag. Nil for lightweight tags.
    public let taggedAt: Date?
    public let message: String?
    /// Local branch where the tagged commit was authored / most likely tagged.
    public let branchName: String?

    public init(
        name: String,
        isAnnotated: Bool,
        targetOID: String,
        targetSubject: String? = nil,
        targetAuthor: BranchAuthor? = nil,
        targetDate: Date? = nil,
        tagger: BranchAuthor? = nil,
        taggedAt: Date? = nil,
        message: String? = nil,
        branchName: String? = nil
    ) {
        self.name = name
        self.isAnnotated = isAnnotated
        self.targetOID = targetOID
        self.targetSubject = targetSubject
        self.targetAuthor = targetAuthor
        self.targetDate = targetDate
        self.tagger = tagger
        self.taggedAt = taggedAt
        self.message = message
        self.branchName = branchName
    }
}

public extension GitRepository {
    /// Reads tag metadata (annotated tagger/date/message or lightweight target)
    /// and infers the local branch from the tagged commit's history.
    func tagDetails(named name: String) async throws -> TagDetails {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitError.invalidOutput(command: "for-each-ref", detail: "标签名不能为空")
        }
        let fullRef = "refs/tags/\(trimmed)"
        let format = "%(objecttype)%00%(objectname)%00%(*objectname)%00%(taggername)%00%(taggeremail)%00%(taggerdate:iso-strict)"
        let listing = try await runChecked([
            "for-each-ref",
            "--format=\(format)",
            fullRef,
        ])
        let line = listing.stdoutString
            .components(separatedBy: .newlines)
            .first { !$0.isEmpty } ?? ""
        guard !line.isEmpty else {
            throw GitError.invalidOutput(command: "for-each-ref", detail: "找不到标签 \(trimmed)")
        }
        let fields = line.components(separatedBy: "\0")
        guard fields.count >= 6 else {
            throw GitError.invalidOutput(command: "for-each-ref", detail: "标签字段数量异常")
        }

        let objectType = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let objectName = fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
        let peeledName = fields[2].trimmingCharacters(in: .whitespacesAndNewlines)
        let isAnnotated = objectType == "tag"
        let targetOID = peeledName.isEmpty ? objectName : peeledName
        guard !targetOID.isEmpty else {
            throw GitError.invalidOutput(command: "for-each-ref", detail: "标签没有指向对象")
        }

        let rawTaggerName = fields[3].trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTaggerEmail = fields[4]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        let tagger: BranchAuthor? = isAnnotated && (!rawTaggerName.isEmpty || !rawTaggerEmail.isEmpty)
            ? BranchAuthor(name: rawTaggerName, email: rawTaggerEmail)
            : nil
        let taggedAt = Self.parseTagDate(fields[5])

        var targetSubject: String?
        var targetAuthor: BranchAuthor?
        var targetDate: Date?
        if let commit = try? await commitDetail(oid: targetOID) {
            targetSubject = commit.subject
            targetAuthor = BranchAuthor(name: commit.authorName, email: commit.authorEmail)
            targetDate = commit.authorDate
        }

        var message: String?
        if isAnnotated,
           let rawMessage = try? await output(["for-each-ref", "--format=%(contents)", fullRef]) {
            let cleaned = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { message = cleaned }
        }

        var branchName: String?
        if let inferred = try? await commitOriginBranch(commit: targetOID) {
            branchName = inferred
        }

        return TagDetails(
            name: trimmed,
            isAnnotated: isAnnotated,
            targetOID: targetOID,
            targetSubject: targetSubject,
            targetAuthor: targetAuthor,
            targetDate: targetDate,
            tagger: tagger,
            taggedAt: taggedAt,
            message: message,
            branchName: branchName
        )
    }

    private static func parseTagDate(_ raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let date = try? Date(text, strategy: .iso8601) {
            return date
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}
