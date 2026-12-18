import Foundation
import os

/// Categories shared by the unified logger. The raw value is written to the
/// file so a support log can be filtered without knowing Swift's type names.
enum KnotLogCategory: String {
    case app
    case git
    case ui
}

/// Unified app logger: every entry goes to `os.Logger` (Console.app) and,
/// when local logging is enabled, to one file per day.
///
/// The file sink is deliberately independent of SwiftUI and `@AppStorage` so
/// it can also be used while the app is launching, before any view exists.
enum KnotLog {
    static let defaultDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Knot", isDirectory: true)
    static let defaultDirectoryPath = defaultDirectoryURL.path
    static let defaultRetentionDays = 7
    static let maximumRetentionDays = 30
    static let filePrefix = "knot-"

    private static let subsystem = "com.knot.gitclient"
    private static let appLogger = Logger(subsystem: subsystem, category: "app")
    private static let gitLogger = Logger(subsystem: subsystem, category: "git")
    private static let uiLogger = Logger(subsystem: subsystem, category: "ui")

    private static let state = State()
    private static let writeQueue = DispatchQueue(
        label: "com.knot.gitclient.local-log",
        qos: .utility
    )

    // MARK: - Configuration

    /// Reads the same defaults as the Diagnostics pane. Called once at launch,
    /// before any repository operation runs.
    static func bootstrapFromDefaults() {
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: "settings.localLoggingEnabled") as? Bool ?? false
        let path = defaults.string(forKey: "settings.localLogPath") ?? defaultDirectoryPath
        let days = defaults.object(forKey: "settings.localLogRetentionDays") as? Int
            ?? defaultRetentionDays
        _ = configure(enabled: enabled, directoryPath: path, retentionDays: days)
    }

    /// Applies a new file-log configuration. Returns a user-facing error when
    /// the directory cannot be created; the `os.Logger` output keeps working.
    @discardableResult
    static func configure(
        enabled: Bool,
        directoryPath: String,
        retentionDays: Int
    ) -> String? {
        let trimmed = directoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = (trimmed.isEmpty ? defaultDirectoryPath : trimmed) as NSString
        let directory = URL(
            fileURLWithPath: expanded.expandingTildeInPath,
            isDirectory: true
        ).standardizedFileURL
        let days = min(max(retentionDays, 1), maximumRetentionDays)

        if enabled {
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
            } catch {
                state.update(
                    enabled: false,
                    directory: directory,
                    retentionDays: days
                )
                return error.localizedDescription
            }
        }

        state.update(enabled: enabled, directory: directory, retentionDays: days)
        guard enabled else { return nil }

        writeQueue.async {
            ensureFileExists(in: directory)
            cleanup(in: directory, retentionDays: days, force: true)
        }
        info(.app, "local logging enabled at \(directory.path), retention=\(days)d")
        return nil
    }

    /// Directory currently used by the file sink. Diagnostics uses this for
    /// “Reveal log folder” even before the first line is written.
    static var configuredDirectoryURL: URL {
        state.snapshot().directory
    }

    // MARK: - Public logging

    static func debug(
        _ category: KnotLogCategory,
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: Int = #line
    ) {
        write(level: "DEBUG", category: category, message(), file: file, function: function, line: line)
    }

    static func info(
        _ category: KnotLogCategory,
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: Int = #line
    ) {
        write(level: "INFO", category: category, message(), file: file, function: function, line: line)
    }

    static func warning(
        _ category: KnotLogCategory,
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: Int = #line
    ) {
        write(level: "WARN", category: category, message(), file: file, function: function, line: line)
    }

    static func error(
        _ category: KnotLogCategory,
        _ message: @autoclosure () -> String,
        file: String = #fileID,
        function: String = #function,
        line: Int = #line
    ) {
        write(level: "ERROR", category: category, message(), file: file, function: function, line: line)
    }

    // MARK: - Sink

    private static func write(
        level: String,
        category: KnotLogCategory,
        _ rawMessage: String,
        file: String,
        function: String,
        line: Int
    ) {
        // A newline inside a Git error must not break the one-entry-per-line
        // format that support scripts rely on.
        let message = rawMessage
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\n    ")
        let entry = "\(timestamp()) [\(level)] [\(category.rawValue)] \(message)"
        logToSystem(level: level, category: category, entry: entry)

        let config = state.snapshot()
        guard config.enabled else { return }
        writeQueue.async {
            append(entry, to: config.directory, retentionDays: config.retentionDays)
        }
    }

    private static func logToSystem(
        level: String,
        category: KnotLogCategory,
        entry: String
    ) {
        let type: OSLogType
        switch level {
        case "ERROR": type = .error
        case "WARN": type = .default
        case "DEBUG": type = .debug
        default: type = .info
        }

        switch category {
        case .app:
            appLogger.log(level: type, "\(entry, privacy: .public)")
        case .git:
            gitLogger.log(level: type, "\(entry, privacy: .public)")
        case .ui:
            uiLogger.log(level: type, "\(entry, privacy: .public)")
        }
    }

    private static func append(
        _ entry: String,
        to directory: URL,
        retentionDays: Int
    ) {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let day = dayStamp(for: Date())
            let fileURL = directory.appendingPathComponent(
                "\(filePrefix)\(day).log",
                isDirectory: false
            )
            let created = !FileManager.default.fileExists(atPath: fileURL.path)
            if created {
                FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: fileURL)
            try handle.seekToEnd()
            if created {
                let header = "=== Knot log session \(timestamp()) ===\n"
                try handle.write(contentsOf: Data(header.utf8))
            }
            try handle.write(contentsOf: Data((entry + "\n").utf8))
            try handle.close()
            cleanup(in: directory, retentionDays: retentionDays, force: false)
        } catch {
            // File logging is best-effort. Do not recurse into KnotLog here:
            // a failing volume must not turn every log call into another log.
        }
    }

    private static func ensureFileExists(in directory: URL) {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let fileURL = directory.appendingPathComponent(
                "\(filePrefix)\(dayStamp(for: Date())).log",
                isDirectory: false
            )
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                let created = FileManager.default.createFile(atPath: fileURL.path, contents: nil)
                if created {
                    let handle = try? FileHandle(forWritingTo: fileURL)
                    try? handle?.write(contentsOf: Data(
                        "=== Knot log session \(timestamp()) ===\n".utf8
                    ))
                    try? handle?.close()
                }
            }
        } catch {
            // Reported by the next append attempt or by the settings error.
        }
    }

    // MARK: - Retention

    private static func cleanup(
        in directory: URL,
        retentionDays: Int,
        force: Bool
    ) {
        let today = dayStamp(for: Date())
        guard force || state.claimCleanup(for: today) else { return }
        if force { _ = state.claimCleanup(for: today) }

        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: Date())
        guard let cutoff = calendar.date(
            byAdding: .day,
            value: -(max(1, retentionDays) - 1),
            to: startOfToday
        ) else { return }

        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return }

        for file in files {
            guard file.lastPathComponent.hasPrefix(filePrefix),
                  file.pathExtension.lowercased() == "log",
                  let date = fileDate(from: file.lastPathComponent),
                  date < cutoff
            else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func fileDate(from fileName: String) -> Date? {
        guard fileName.hasPrefix(filePrefix) else { return nil }
        let start = fileName.index(fileName.startIndex, offsetBy: filePrefix.count)
        guard let end = fileName.index(start, offsetBy: 10, limitedBy: fileName.endIndex) else {
            return nil
        }
        let stamp = String(fileName[start..<end])
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: stamp)
    }

    // MARK: - Formatters

    private static let formatterLock = NSLock()

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = .current
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func timestamp() -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return isoFormatter.string(from: Date())
    }

    private static func dayStamp(for date: Date) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return dayFormatter.string(from: date)
    }

    // MARK: - Atomic configuration

    private struct Configuration {
        let enabled: Bool
        let directory: URL
        let retentionDays: Int
    }

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var enabled = false
        private var directory = KnotLog.defaultDirectoryURL
        private var retentionDays = KnotLog.defaultRetentionDays
        private var lastCleanupDay = ""

        func update(enabled: Bool, directory: URL, retentionDays: Int) {
            lock.lock()
            self.enabled = enabled
            self.directory = directory
            self.retentionDays = retentionDays
            lock.unlock()
        }

        func snapshot() -> Configuration {
            lock.lock()
            defer { lock.unlock() }
            return Configuration(
                enabled: enabled,
                directory: directory,
                retentionDays: retentionDays
            )
        }

        /// Returns true exactly once per calendar day so retention scanning
        /// does not run after every Git command.
        func claimCleanup(for day: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard lastCleanupDay != day else { return false }
            lastCleanupDay = day
            return true
        }
    }
}