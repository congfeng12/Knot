import CryptoKit
import Foundation

/// A backing-up snapshot of one path before a destructive operation.
public struct UndoPathBackup: Sendable {
    public enum Kind: String, Sendable {
        case file
        case symlink
        case directory
        case missing
    }

    public let relativePath: String
    public let kind: Kind
    /// Path inside the entry directory holding the copied bytes/tree.
    public let payloadRelativePath: String?
    public let linkTarget: String?
    public let permissions: Int?
    /// Digest of the path immediately after the destructive operation. Nil for
    /// auxiliary collision backups that are restored without a post-state check.
    public let digestAfter: String?

    public init(
        relativePath: String,
        kind: Kind,
        payloadRelativePath: String? = nil,
        linkTarget: String? = nil,
        permissions: Int? = nil,
        digestAfter: String? = nil
    ) {
        self.relativePath = relativePath
        self.kind = kind
        self.payloadRelativePath = payloadRelativePath
        self.linkTarget = linkTarget
        self.permissions = permissions
        self.digestAfter = digestAfter
    }

    public func withDigestAfter(_ digest: String?) -> UndoPathBackup {
        UndoPathBackup(
            relativePath: relativePath,
            kind: kind,
            payloadRelativePath: payloadRelativePath,
            linkTarget: linkTarget,
            permissions: permissions,
            digestAfter: digest
        )
    }
}

/// One undoable operation. Entries are kept in memory by RepoSession while
/// their file backups live in UndoStore's app-support directory.
public struct UndoEntry: Sendable {
    public enum Kind: Sendable {
        case discardFiles([UndoPathBackup], headOID: String?, branch: String?, detached: Bool)
        case discardHunk(UndoPathBackup, headOID: String?, branch: String?, detached: Bool)
        case hardReset(
            originalHead: String,
            originalBranch: String?,
            detached: Bool,
            postOperationHead: String,
            backupOID: String?,
            bundlePath: String?,
            untrackedCollisions: [UndoPathBackup],
            postOperationStatus: String
        )
    }

    public let id: UUID
    public let repoPath: String
    public let entryDirectory: URL
    public let createdAt: Date
    public let kind: Kind

    public init(id: UUID = UUID(), repoPath: String, entryDirectory: URL, kind: Kind) {
        self.id = id
        self.repoPath = repoPath
        self.entryDirectory = entryDirectory
        self.createdAt = Date()
        self.kind = kind
    }

    public var title: String {
        switch kind {
        case .discardFiles(let paths, _, _, _):
            return "撤销丢弃 \(paths.count) 个文件"
        case .discardHunk(let backup, _, _, _):
            return "撤销丢弃更改：\(backup.relativePath)"
        case .hardReset:
            return "撤销 Hard Reset"
        }
    }
}

public struct UndoStatus: Sendable {
    public let canUndo: Bool
    public let title: String?

    public init(canUndo: Bool, title: String?) {
        self.canUndo = canUndo
        self.title = title
    }
}

public enum UndoStoreError: Error, LocalizedError, Sendable {
    case invalidPath(String)
    case tooLarge(String)
    case stateChanged(String)
    case missingBackup(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPath(let path):
            return "非法仓库路径：\(path)"
        case .tooLarge(let path):
            return "\(path) 超过撤销备份大小上限（20 MB），无法执行该破坏性操作"
        case .stateChanged(let path):
            return "\(path) 在操作后已被修改，无法自动撤销"
        case .missingBackup(let path):
            return "撤销备份缺失：\(path)"
        }
    }
}

/// File-backed undo storage outside the repository so no custom git refs are
/// ever created (custom refs would appear in `git log --all` and mirrors).
public actor UndoStore {
    public static let maxEntryBytes = 20 * 1024 * 1024
    private let baseDirectory: URL

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.temporaryDirectory
            self.baseDirectory = appSupport
                .appendingPathComponent("Knot", isDirectory: true)
                .appendingPathComponent("Undo", isDirectory: true)
        }
    }

    /// Creates a fresh entry directory for `repoPath` and prunes expired ones.
    /// Entries still referenced by the in-memory undo stack must be preserved.
    public func beginEntry(repoPath: String, preserving: Set<URL> = []) throws -> URL {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        pruneExpired(repoPath: repoPath, preserving: preserving)
        let repoHash = Self.stableHash(repoPath)
        let repoDir = baseDirectory.appendingPathComponent(repoHash, isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: repoDir.path)
        let entry = repoDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: entry.path)
        return entry
    }

    /// Backs up each affected path. Missing paths are recorded as `.missing`
    /// so undoing a discard of an already-deleted tracked file removes it again.
    public func backupPaths(
        entryDirectory: URL,
        repoRoot: URL,
        paths: [String]
    ) throws -> [UndoPathBackup] {
        var backups: [UndoPathBackup] = []
        var totalBytes = 0
        let files = FileManager.default
        for (index, path) in paths.enumerated() {
            let url = try Self.entryURL(repoRoot: repoRoot, relativePath: path)
            guard let attributes = try? files.attributesOfItem(atPath: url.path) else {
                backups.append(UndoPathBackup(relativePath: path, kind: .missing))
                continue
            }
            let type = (attributes[.type] as? FileAttributeType) ?? .typeUnknown
            if type == .typeSymbolicLink {
                let target = try files.destinationOfSymbolicLink(atPath: url.path)
                backups.append(UndoPathBackup(relativePath: path, kind: .symlink, linkTarget: target))
            } else if type == .typeDirectory {
                let payloadName = "backup-\(index)"
                let payloadURL = entryDirectory.appendingPathComponent(payloadName, isDirectory: true)
                totalBytes += try Self.treeSize(url)
                guard totalBytes <= Self.maxEntryBytes else {
                    throw UndoStoreError.tooLarge(path)
                }
                try Self.copyTree(from: url, to: payloadURL)
                let perms = (attributes[.posixPermissions] as? NSNumber)?.intValue
                backups.append(UndoPathBackup(
                    relativePath: path,
                    kind: .directory,
                    payloadRelativePath: payloadName,
                    permissions: perms
                ))
            } else {
                let payloadName = "backup-\(index)"
                let payloadURL = entryDirectory.appendingPathComponent(payloadName)
                let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
                totalBytes += size
                guard totalBytes <= Self.maxEntryBytes else {
                    throw UndoStoreError.tooLarge(path)
                }
                try files.copyItem(at: url, to: payloadURL)
                try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: payloadURL.path)
                let perms = (attributes[.posixPermissions] as? NSNumber)?.intValue
                backups.append(UndoPathBackup(
                    relativePath: path,
                    kind: .file,
                    payloadRelativePath: payloadName,
                    permissions: perms
                ))
            }
        }
        return backups
    }

    /// Computes the post-operation digest for each backed-up path. Call this
    /// after executing the destructive command.
    public func finalizeBackups(
        _ backups: [UndoPathBackup],
        entryDirectory: URL,
        repoRoot: URL
    ) throws -> [UndoPathBackup] {
        var result: [UndoPathBackup] = []
        for backup in backups {
            let url = try Self.entryURL(repoRoot: repoRoot, relativePath: backup.relativePath)
            let digest = try Self.digest(at: url)
            result.append(backup.withDigestAfter(digest))
        }
        return result
    }

    public func currentDigest(repoRoot: URL, path: String) throws -> String {
        let url = try Self.entryURL(repoRoot: repoRoot, relativePath: path)
        return try Self.digest(at: url)
    }

    /// Restores backups in order. If `verifyDigests` is true, current path
    /// state must match each recorded post-digest (prevents overwriting later edits).
    public func restore(
        backups: [UndoPathBackup],
        entryDirectory: URL,
        repoRoot: URL,
        verifyDigests: Bool
    ) throws {
        let files = FileManager.default
        struct ValidatedBackup {
            let backup: UndoPathBackup
            let url: URL
            let payloadURL: URL?
        }
        // 先完整预检所有目标与备份文件，确认失败时不会留下被删除的当前文件。
        var validated: [ValidatedBackup] = []
        validated.reserveCapacity(backups.count)
        for backup in backups {
            let url = try Self.entryURL(repoRoot: repoRoot, relativePath: backup.relativePath)
            if verifyDigests, let expected = backup.digestAfter {
                let current = try Self.digest(at: url)
                guard current == expected else {
                    throw UndoStoreError.stateChanged(backup.relativePath)
                }
            }
            var payloadURL: URL?
            switch backup.kind {
            case .missing:
                break
            case .symlink:
                guard backup.linkTarget != nil else {
                    throw UndoStoreError.missingBackup(backup.relativePath)
                }
            case .directory, .file:
                guard let payload = backup.payloadRelativePath else {
                    throw UndoStoreError.missingBackup(backup.relativePath)
                }
                let candidate = entryDirectory.appendingPathComponent(payload)
                guard files.fileExists(atPath: candidate.path) else {
                    throw UndoStoreError.missingBackup(backup.relativePath)
                }
                payloadURL = candidate
            }
            validated.append(ValidatedBackup(backup: backup, url: url, payloadURL: payloadURL))
        }

        for item in validated {
            let backup = item.backup
            let url = item.url
            if files.fileExists(atPath: url.path) || (try? files.attributesOfItem(atPath: url.path)) != nil {
                try files.removeItem(at: url)
            }
            switch backup.kind {
            case .missing:
                break
            case .symlink:
                guard let target = backup.linkTarget else {
                    throw UndoStoreError.missingBackup(backup.relativePath)
                }
                try files.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try files.createSymbolicLink(atPath: url.path, withDestinationPath: target)
            case .directory, .file:
                guard let payloadURL = item.payloadURL else {
                    throw UndoStoreError.missingBackup(backup.relativePath)
                }
                try files.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if backup.kind == .directory {
                    try Self.copyTree(from: payloadURL, to: url)
                } else {
                    try files.copyItem(at: payloadURL, to: url)
                }
                if let permissions = backup.permissions {
                    try? files.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
                }
            }
        }
    }

    public func removeEntry(_ entryDirectory: URL) {
        try? FileManager.default.removeItem(at: entryDirectory)
    }

    // MARK: - Helpers

    private func pruneExpired(repoPath: String, preserving: Set<URL>) {
        let repoDir = baseDirectory.appendingPathComponent(Self.stableHash(repoPath), isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: repoDir,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        let preservedPaths = Set(preserving.map { $0.standardizedFileURL.path })
        for entry in entries {
            if preservedPaths.contains(entry.standardizedFileURL.path) { continue }
            let date = (try? entry.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if date < cutoff {
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }

    static func stableHash(_ value: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    /// Validates a repo-relative path without following the final symlink.
    static func entryURL(repoRoot: URL, relativePath: String) throws -> URL {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              relativePath != ".",
              relativePath != "..",
              !relativePath.split(separator: "/").contains("..") else {
            throw UndoStoreError.invalidPath(relativePath)
        }
        let url = repoRoot.appendingPathComponent(relativePath)
        let rootResolved = repoRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let parentResolved = url.deletingLastPathComponent()
            .resolvingSymlinksInPath().standardizedFileURL.path
        let contained = rootResolved == "/"
            ? parentResolved.hasPrefix("/")
            : (parentResolved == rootResolved || parentResolved.hasPrefix(rootResolved + "/"))
        guard contained else { throw UndoStoreError.invalidPath(relativePath) }
        return url
    }

    private static func digest(at url: URL) throws -> String {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return "missing"
        }
        let type = (attributes[.type] as? FileAttributeType) ?? .typeUnknown
        if type == .typeSymbolicLink {
            let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) ?? ""
            return "link:" + sha256(Data(target.utf8))
        }
        if type == .typeDirectory {
            var parts = ["dir"]
            let children = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: nil,
                options: []
            ).sorted { $0.lastPathComponent < $1.lastPathComponent }
            for child in children {
                parts.append(child.lastPathComponent + "=" + (try digest(at: child)))
            }
            return sha256(Data(parts.joined(separator: "\n").utf8))
        }
        let data = try Data(contentsOf: url)
        return "file:" + sha256(data)
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func treeSize(_ url: URL) throws -> Int {
        let files = FileManager.default
        guard let attributes = try? files.attributesOfItem(atPath: url.path) else { return 0 }
        let type = (attributes[.type] as? FileAttributeType) ?? .typeUnknown
        if type == .typeDirectory {
            let children = try files.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            return try children.reduce(0) { try $0 + treeSize($1) }
        }
        if type == .typeSymbolicLink { return 0 }
        return (attributes[.size] as? NSNumber)?.intValue ?? 0
    }

    private static func copyTree(from source: URL, to destination: URL) throws {
        let files = FileManager.default
        let attributes = try files.attributesOfItem(atPath: source.path)
        let type = (attributes[.type] as? FileAttributeType) ?? .typeUnknown
        if type == .typeSymbolicLink {
            let target = try files.destinationOfSymbolicLink(atPath: source.path)
            try files.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try files.createSymbolicLink(atPath: destination.path, withDestinationPath: target)
            return
        }
        if type == .typeDirectory {
            try files.createDirectory(
                at: destination,
                withIntermediateDirectories: true
            )
            let children = try files.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
            for child in children {
                try copyTree(
                    from: child,
                    to: destination.appendingPathComponent(child.lastPathComponent)
                )
            }
            if let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue {
                try? files.setAttributes([.posixPermissions: permissions], ofItemAtPath: destination.path)
            }
            return
        }
        try files.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try files.copyItem(at: source, to: destination)
        if let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue {
            try? files.setAttributes([.posixPermissions: permissions], ofItemAtPath: destination.path)
        }
    }
}
