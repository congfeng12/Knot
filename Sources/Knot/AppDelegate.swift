import AppKit

extension Notification.Name {
    /// Posted when Finder (or `open -a Knot <dir>`) asks Knot to open folders.
    static let knotOpenURLs = Notification.Name("knot.openURLs")
}

/// Handles Finder "Open With" / `open -a Knot` requests and keeps them until the
/// SwiftUI scene is ready to consume them.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static var pendingURLs: [URL] = []

    static func consumePendingURLs() -> [URL] {
        defer { pendingURLs.removeAll() }
        return pendingURLs
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        AppDelegate.pendingURLs.append(contentsOf: urls)
        NotificationCenter.default.post(name: .knotOpenURLs, object: urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            NSApplication.shared.windows.first?.makeKeyAndOrderFront(nil)
        }
        return true
    }
}
