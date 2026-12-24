import Foundation
import GitKit

/// Persists which files were marked as viewed in merge code review.
/// Entries are scoped by repository and source/target refs, and validated
/// against the current diff fingerprint so a file is only shown as viewed
/// while its diff has not changed since it was reviewed.
public enum MergeReviewViewedStore {
    public static let storageKey = "settings.mergeReview.viewedFiles"

    /// Stable review path: new path when present, otherwise deleted old path.
    public static func reviewPath(for file: FileDiff) -> String {
        file.newPath.isEmpty ? file.oldPath : file.newPath
    }

    /// Basic FNV-1a hash of all fields that make up a file diff. Hunk and line
    /// contents, line numbers, file flags and metadata are included so any
    /// change invalidates the previous viewed marker.
    public static func fingerprint(for file: FileDiff) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        func feed(_ value: String) {
            for byte in value.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01B3
            }
            hash ^= 0x1F
            hash = hash &* 0x0000_0100_0000_01B3
        }
        feed(file.oldPath)
        feed(file.newPath)
        feed(file.kind.rawValue)
        feed(file.isNewFile ? "1" : "0")
        feed(file.isDeletedFile ? "1" : "0")
        feed(file.oldMode ?? "")
        feed(file.newMode ?? "")
        feed(file.notice ?? "")
        feed(file.isTruncated ? "1" : "0")
        feed(String(file.hunks.count))
        for hunk in file.hunks {
            feed(hunk.header)
            feed(String(hunk.oldStart))
            feed(String(hunk.oldCount))
            feed(String(hunk.newStart))
            feed(String(hunk.newCount))
            feed(hunk.section)
            feed(String(hunk.lines.count))
            for line in hunk.lines {
                feed(line.kind.rawValue)
                feed(line.text)
                feed(line.oldLineNumber.map(String.init) ?? "-")
                feed(line.newLineNumber.map(String.init) ?? "-")
                feed(line.hasNoNewlineAtEOF ? "1" : "0")
            }
        }
        return String(hash, radix: 16)
    }

    public static func scopeKey(
        repositoryPath: String,
        sourceRef: String,
        targetRef: String
    ) -> String {
        let path = URL(fileURLWithPath: repositoryPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
            .precomposedStringWithCanonicalMapping
            .lowercased()
        return "\(path)|\(sourceRef)→\(targetRef)"
    }

    /// Returns paths whose stored fingerprint matches the current file diff.
    public static func reviewedPaths(
        files: [FileDiff],
        scopeKey: String,
        defaults: UserDefaults = .standard
    ) -> Set<String> {
        let stored = loadState(defaults: defaults)[scopeKey] ?? [:]
        guard !stored.isEmpty else { return [] }
        var result = Set<String>()
        for file in files {
            let path = reviewPath(for: file)
            if stored[path] == fingerprint(for: file) {
                result.insert(path)
            }
        }
        return result
    }

    /// Persists or removes a viewed marker for one file diff.
    public static func setReviewed(
        _ reviewed: Bool,
        file: FileDiff,
        scopeKey: String,
        defaults: UserDefaults = .standard
    ) {
        var state = loadState(defaults: defaults)
        var entries = state[scopeKey] ?? [:]
        let path = reviewPath(for: file)
        if reviewed {
            entries[path] = fingerprint(for: file)
        } else {
            entries.removeValue(forKey: path)
        }
        if entries.isEmpty {
            state.removeValue(forKey: scopeKey)
        } else {
            state[scopeKey] = entries
        }
        saveState(state, defaults: defaults)
    }

    public static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: storageKey)
    }

    private static func loadState(defaults: UserDefaults) -> [String: [String: String]] {
        guard let data = defaults.data(forKey: storageKey),
              let state = try? JSONDecoder().decode([String: [String: String]].self, from: data) else {
            return [:]
        }
        return state
    }

    private static func saveState(_ state: [String: [String: String]], defaults: UserDefaults) {
        guard !state.isEmpty else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
