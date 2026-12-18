import Foundation

extension GitRepository {
    /// Lightweight HEAD resolution for repositories using loose refs or
    /// `packed-refs`. Any unsupported layout (reftable, linked worktree oddities,
    /// parse errors, races) falls back to `git rev-parse`.
    public func resolvedHEADFast() async -> String? {
        if let fast = Self.readHEADFromFiles(gitDirectory: gitDirectoryURL) {
            return fast
        }
        return try? await resolvedHEAD()
    }

    private static func readHEADFromFiles(gitDirectory: URL) -> String?? {
        let fm = FileManager.default
        let headURL = gitDirectory.appendingPathComponent("HEAD")
        // Reftable and unusual gitdir layouts are delegated to git.
        if fm.fileExists(atPath: gitDirectory.appendingPathComponent("reftable").path) {
            return nil
        }
        guard let rawHead = try? String(contentsOf: headURL, encoding: .utf8) else {
            return nil
        }
        let head = rawHead.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty else { return .some(nil) }

        let commonDir: URL
        let commonDirFile = gitDirectory.appendingPathComponent("commondir")
        if let rawCommon = try? String(contentsOf: commonDirFile, encoding: .utf8) {
            let path = rawCommon.trimmingCharacters(in: .whitespacesAndNewlines)
            if path.isEmpty { return nil }
            commonDir = URL(fileURLWithPath: path, relativeTo: gitDirectory).standardizedFileURL
        } else {
            commonDir = gitDirectory
        }

        if !head.hasPrefix("ref: ") {
            return isValidOID(head) ? .some(head) : nil
        }

        var refName = String(head.dropFirst("ref: ".count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var depth = 0
        while depth < 8 {
            guard !refName.isEmpty,
                  !refName.contains(".."),
                  !refName.hasPrefix("/") else {
                return nil
            }
            if reftableExists(at: [gitDirectory, commonDir]) { return nil }
            let candidates = [
                gitDirectory.appendingPathComponent(refName),
                commonDir.appendingPathComponent(refName),
            ]
            var foundLoose = false
            for candidate in candidates {
                guard fm.fileExists(atPath: candidate.path) else { continue }
                guard let raw = try? String(contentsOf: candidate, encoding: .utf8) else {
                    return nil
                }
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if value.hasPrefix("ref: ") {
                    refName = String(value.dropFirst("ref: ".count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    depth += 1
                    foundLoose = true
                    break
                }
                return isValidOID(value) ? .some(value) : nil
            }
            if foundLoose { continue }
            for directory in [commonDir, gitDirectory] {
                let packed = directory.appendingPathComponent("packed-refs")
                if let oid = PackedRefsCache.shared.resolve(packedRefs: packed, refName: refName) {
                    return isValidOID(oid) ? .some(oid) : nil
                }
            }
            return nil
        }
        return nil
    }

    private static func reftableExists(at directories: [URL]) -> Bool {
        directories.contains {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("reftable").path)
        }
    }

    private static func isValidOID(_ value: String) -> Bool {
        (value.count == 40 || value.count == 64) && value.allSatisfy(\.isHexDigit)
    }
}

/// Caches parsed `packed-refs` by path + mtime/size so repeated HEAD lookups
/// do not re-read the entire packed-refs file on every refresh.
private final class PackedRefsCache: @unchecked Sendable {
    static let shared = PackedRefsCache()
    private let lock = NSLock()
    private var entries: [String: (stamp: String, refs: [String: String])] = [:]
    private let maxEntries = 16

    func resolve(packedRefs url: URL, refName: String) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let stamp = "\(modified)-\(size)"
        let key = url.path
        lock.lock()
        if let entry = entries[key], entry.stamp == stamp {
            let refs = entry.refs
            lock.unlock()
            return refs[refName]
        }
        lock.unlock()
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var map: [String: String] = [:]
        for line in raw.split(separator: "\n") {
            guard !line.hasPrefix("#"), !line.hasPrefix("^") else { continue }
            let fields = line.split(separator: " ", maxSplits: 1)
            guard fields.count == 2 else { continue }
            map[String(fields[1])] = String(fields[0])
        }
        lock.lock()
        if entries.count >= maxEntries {
            entries.removeAll()
        }
        entries[key] = (stamp, map)
        lock.unlock()
        return map[refName]
    }
}
