import Foundation
import PlatformKit

/// Development/UI-verification launches pass `KNOT_*` debug flags. They must
/// never overwrite or restore the user's real workspace state, otherwise a
/// locally built preview app can wipe the project column after verification.
enum WorkspaceEnvironment {
    static let isEphemeral: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("KNOT_") }
        #else
        false
        #endif
    }()
}

/// Mirrors the persisted workspace session (open project tabs, active project,
/// recent repositories) into a stable Application Support file. App updates
/// replace the `.app` bundle and may relaunch before UserDefaults finishes
/// flushing; this snapshot is written atomically and restored only for keys
/// missing from UserDefaults, so explicit clears/removals still win.
enum WorkspaceSnapshotStore {
    private static let backupKeys: [String] = [
        "settings.openTabPaths",
        "settings.activeTabPath",
        "settings.openTabsShowingHome",
        "settings.lastRepositoryPath",
        "knot.recentRepositories",
        "knot.recentRepositoriesOpenedAt",
        ProjectRemarkStore.storageKey,
        ProjectGroupStore.groupsKey,
        ProjectGroupStore.assignmentsKey,
        ProjectGroupStore.collapsedKey,
        WorktreeProjectGrouping.collapsedDefaultsKey,
    ]

    /// Workspace keys must survive a "reset all settings" pass; otherwise the
    /// next snapshot write persists an empty tab list and destroys restoration.
    static let workspaceKeys: Set<String> = [
        "settings.openTabPaths",
        "settings.activeTabPath",
        "settings.openTabsShowingHome",
        "settings.lastRepositoryPath",
        "knot.recentRepositories",
        "knot.recentRepositoriesOpenedAt",
        ProjectRemarkStore.storageKey,
        ProjectGroupStore.groupsKey,
        ProjectGroupStore.assignmentsKey,
        ProjectGroupStore.collapsedKey,
        WorktreeProjectGrouping.collapsedDefaultsKey,
    ]

    static func isWorkspaceKey(_ key: String) -> Bool {
        workspaceKeys.contains(key)
    }

    private static var fileURL: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("Knot", isDirectory: true)
            .appendingPathComponent("workspace-state.plist", isDirectory: false)
    }

    private static let saveQueue = DispatchQueue(
        label: "com.knot.workspace.snapshot",
        qos: .utility
    )
    private static let saveLock = NSLock()
    private static var pendingData: Data?
    private static var saveScheduled = false

    private static func snapshotData(defaults: UserDefaults) -> Data? {
        var values: [String: Any] = [:]
        for key in backupKeys {
            if let value = defaults.object(forKey: key) {
                values[key] = value
            }
        }
        return try? PropertyListSerialization.data(
            fromPropertyList: values,
            format: .binary,
            options: 0
        )
    }

    private static func write(_ data: Data, to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
        } catch {
            // Best-effort redundancy; UserDefaults remains the primary store.
        }
    }

    /// Captures the current workspace snapshot and writes it off the main
    /// thread, coalescing rapid tab/recent changes into one trailing write.
    static func save(defaults: UserDefaults = .standard) {
        guard !WorkspaceEnvironment.isEphemeral,
              let data = snapshotData(defaults: defaults) else { return }
        saveLock.lock()
        pendingData = data
        let shouldSchedule = !saveScheduled
        if shouldSchedule { saveScheduled = true }
        saveLock.unlock()
        guard shouldSchedule else { return }
        let url = fileURL
        saveQueue.asyncAfter(deadline: .now() + 0.08) {
            saveLock.lock()
            let latest = pendingData
            pendingData = nil
            saveScheduled = false
            if let latest {
                write(latest, to: url)
            }
            saveLock.unlock()
        }
    }

    /// Synchronous write for relaunch/reset paths that must be durable before
    /// returning. It also cancels any queued debounce payload so an older
    /// snapshot cannot overwrite this newer one.
    static func saveNow(defaults: UserDefaults = .standard) {
        guard !WorkspaceEnvironment.isEphemeral,
              let data = snapshotData(defaults: defaults) else { return }
        saveLock.lock()
        pendingData = nil
        saveScheduled = false
        write(data, to: fileURL)
        saveLock.unlock()
    }

    static func restoreIfNeeded(defaults: UserDefaults = .standard) {
        guard !WorkspaceEnvironment.isEphemeral else { return }
        guard let data = try? Data(contentsOf: fileURL),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any] else {
            return
        }
        let collectionKeys: Set<String> = [
            "settings.openTabPaths",
            "knot.recentRepositories",
        ]
        for key in backupKeys {
            guard let value = plist[key] else { continue }
            let current = defaults.object(forKey: key)
            let shouldRestore: Bool
            if current == nil {
                shouldRestore = true
            } else if collectionKeys.contains(key),
                      let currentArray = current as? [Any],
                      currentArray.isEmpty,
                      let backupArray = value as? [Any],
                      !backupArray.isEmpty {
                // Some replacement/install paths reset the key to an empty
                // array rather than removing it; restore the backup only when
                // the backup itself is non-empty (an intentional "close all
                // tabs" saves an empty backup too).
                shouldRestore = true
            } else {
                shouldRestore = false
            }
            if shouldRestore {
                defaults.set(value, forKey: key)
            }
        }
    }
}
