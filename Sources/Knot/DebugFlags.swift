import Foundation

/// Debug-only environment hooks. Release builds always return `nil`, so
/// shipping binaries cannot be influenced by `KNOT_*` variables.
enum DebugFlags {
    static var isEnabled: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    static func string(_ key: String) -> String? {
        guard isEnabled else { return nil }
        return ProcessInfo.processInfo.environment[key]
    }

    static func isOn(_ key: String) -> Bool {
        string(key) == "1"
    }
}
