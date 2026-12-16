import CryptoKit
import Foundation
import GitKit

/// Disk cache for immutable repository summaries keyed by repository path and
/// HEAD OID. Entries expire after 7 days and the newest 20 are retained per
/// repository. Corrupt or unreadable entries are ignored and rewritten.
public struct RepositorySummaryDiskCache: Sendable {
    public static let shared = RepositorySummaryDiskCache()

    private let rootDirectory: URL
    private let ttl: TimeInterval
    private let maxEntries: Int

    private struct Envelope: Codable {
        let schemaVersion: Int
        let summary: RepositorySummary
    }

    public init(
        rootDirectory: URL? = nil,
        ttl: TimeInterval = 7 * 24 * 60 * 60,
        maxEntries: Int = 20
    ) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.temporaryDirectory
            self.rootDirectory = base
                .appendingPathComponent("Knot", isDirectory: true)
                .appendingPathComponent("Cache", isDirectory: true)
                .appendingPathComponent("summary", isDirectory: true)
        }
        self.ttl = ttl
        self.maxEntries = max(1, maxEntries)
    }

    public func read(repoPath: String, headOID: String) -> RepositorySummary? {
        guard Self.isValidOID(headOID) else { return nil }
        let file = cacheFile(repoPath: repoPath, headOID: headOID)
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: file.path),
              let modified = attributes[.modificationDate] as? Date else {
            return nil
        }
        if Date().timeIntervalSince(modified) > ttl {
            try? fm.removeItem(at: file)
            return nil
        }
        guard let data = try? Data(contentsOf: file),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.schemaVersion == 1 else {
            return nil
        }
        return envelope.summary
    }

    public func write(_ summary: RepositorySummary, repoPath: String, headOID: String) {
        guard Self.isValidOID(headOID) else { return }
        let fm = FileManager.default
        let directory = repoDirectory(repoPath: repoPath)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let envelope = Envelope(schemaVersion: 1, summary: summary)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(envelope)
            try data.write(to: cacheFile(repoPath: repoPath, headOID: headOID), options: .atomic)
            prune(directory: directory)
        } catch {
            // Disk caching is best-effort; never fail a summary request for it.
        }
    }

    private func repoDirectory(repoPath: String) -> URL {
        let standardized = URL(fileURLWithPath: repoPath).standardizedFileURL.path
        let digest = SHA256.hash(data: Data(standardized.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return rootDirectory.appendingPathComponent(digest, isDirectory: true)
    }

    private func cacheFile(repoPath: String, headOID: String) -> URL {
        repoDirectory(repoPath: repoPath)
            .appendingPathComponent("\(headOID).json", isDirectory: false)
    }

    private func prune(directory: URL) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let ordered = files.compactMap { url -> (URL, Date)? in
            guard url.pathExtension == "json",
                  let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                  let date = values.contentModificationDate else {
                return nil
            }
            return (url, date)
        }.sorted { $0.1 > $1.1 }
        for item in ordered.dropFirst(maxEntries) {
            try? fm.removeItem(at: item.0)
        }
    }

    private static func isValidOID(_ value: String) -> Bool {
        (value.count == 40 || value.count == 64) && value.allSatisfy(\.isHexDigit)
    }
}
