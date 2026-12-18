import AppKit
import GitKit

extension Notification.Name {
    /// Posted when Finder (or `open -a Knot <dir>`) asks Knot to open folders.
    static let knotOpenURLs = Notification.Name("knot.openURLs")
    /// Posted by the View menu to toggle the repository sidebar.
    static let knotToggleSidebar = Notification.Name("knot.toggleSidebar")
}

/// Handles Finder "Open With" / `open -a Knot` requests and keeps them until the
/// SwiftUI scene is ready to consume them.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static var pendingURLs: [URL] = []
    private let singleInstanceLock = SingleInstanceLock()

    static func consumePendingURLs() -> [URL] {
        defer { pendingURLs.removeAll() }
        return pendingURLs
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Preview/verification launches use ephemeral workspace state and
        // may run beside the installed app without stealing its lock.
        if WorkspaceEnvironment.isEphemeral { return }
        guard singleInstanceLock.acquire() else {
            // A second copy was launched (often by `open -n` or from a
            // different build directory). Bring the existing app forward and
            // leave before SwiftUI creates another window.
            activateExistingInstance()
            NSApp.terminate(nil)
            exit(EXIT_SUCCESS)
        }
    }

    private func activateExistingInstance() {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let existing = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .first { $0.processIdentifier != currentPID }
        _ = existing?.activate(options: [.activateAllWindows])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        KnotLog.bootstrapFromDefaults()
        // GitKit has no dependency on the executable target; install the
        // bridge once so every git invocation can reach the same daily file.
        GitLog.setSink { message in
            KnotLog.info(.git, message)
        }
        KnotLog.info(.app, "Knot launched, macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")

        NSApplication.shared.setActivationPolicy(.regular)
        // Apply the stored appearance before SwiftUI builds the first window.
        // Pinning Aqua here made AppKit-resolved colours disagree with
        // SwiftUI's dark environment, which left labels black on dark cards.
        NSApplication.shared.appearance = AppearanceMode.stored().appearance
        #if DEBUG
        DebugUIHooks.applicationDidFinishLaunching()
        #endif
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        AppDelegate.pendingURLs.append(contentsOf: urls)
        NotificationCenter.default.post(name: .knotOpenURLs, object: urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Prefer the single repository window. Falling back to the first
        // arbitrary window can surface Settings or a stale sheet instead.
        let mainIdentifier = NSUserInterfaceItemIdentifier("knot.main")
        let settingsIdentifier = NSUserInterfaceItemIdentifier("com_apple_SwiftUI_Settings_window")
        let candidate = NSApp.windows.first {
            $0.identifier == mainIdentifier && $0.isVisible
        } ?? NSApp.mainWindow.flatMap {
            $0.identifier == settingsIdentifier ? nil : $0
        } ?? NSApp.windows.first {
            $0.isVisible
                && $0.canBecomeMain
                && !($0 is NSPanel)
                && $0.identifier != settingsIdentifier
        }
        if let candidate {
            if candidate.isMiniaturized { candidate.deminiaturize(nil) }
            candidate.makeKeyAndOrderFront(nil)
            // Returning false prevents SwiftUI's WindowGroup from creating a
            // second window when one is already alive.
            return false
        }
        // No window exists (for example after Close): let SwiftUI recreate it.
        return true
    }

    /// The main scene is a single `Window`, so restoring old window state can
    /// only produce duplicate or stale repository windows. Start from the
    /// stored startup preference instead.
    func applicationShouldRestoreSecureApplicationState(_ app: NSApplication) -> Bool {
        false
    }

    func applicationShouldSaveSecureApplicationState(_ app: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        false
    }

    /// A plain launch should show the existing main window (or the welcome
    /// screen), never an extra untitled document window.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        false
    }
}

#if DEBUG
/// Development-only helpers used by the UI review tooling. They are compiled out
/// of release builds:
/// - `KNOT_SNAPSHOT=/tmp/knot-shot` writes a PNG of the window when it has laid out
///   (plus per-subview captures, which include panes that refuse to composite).
/// - `KNOT_DUMP_MENU=1` prints the resolved main menu and quits.
private enum DebugUIHooks {
    static func applicationDidFinishLaunching() {
        if DebugFlags.string("KNOT_DUMP_MENU") == "1" {
            dumpMenuAfterLaunch()
        }
        if let basePath = DebugFlags.string("KNOT_SNAPSHOT"), !basePath.isEmpty {
            snapshotWindows(basePath: basePath)
        }
    }

    private static func snapshotWindows(basePath: String) {
        let delay = Double(DebugFlags.string("KNOT_SNAPSHOT_DELAY") ?? "") ?? 4.0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            var windows = NSApplication.shared.windows.filter { $0.isVisible && $0.frame.width > 200 }
            for window in windows {
                if let sheet = window.attachedSheet, !windows.contains(where: { $0 === sheet }) {
                    windows.append(sheet)
                }
                for child in window.childWindows ?? [] where !windows.contains(where: { $0 === child }) {
                    windows.append(child)
                }
            }
            for (index, window) in windows.enumerated() {
                guard let view = window.contentView?.superview ?? window.contentView else { continue }
                capture(view, to: "\(basePath)-\(index).png")
                var subviewIndex = 0
                for subview in largeSubviews(of: view) {
                    capture(subview, to: "\(basePath)-\(index)-sub\(subviewIndex).png")
                    subviewIndex += 1
                }
            }
        }
    }

    private static func capture(_ view: NSView, to path: String) {
        guard view.bounds.width > 1, view.bounds.height > 1,
              let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: representation)
        guard let data = representation.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        FileHandle.standardError.write(
            Data("[Knot] snapshot written: \(path) (\(Int(view.bounds.width))x\(Int(view.bounds.height)))\n".utf8)
        )
    }

    private static func largeSubviews(of view: NSView) -> [NSView] {
        var result: [NSView] = []
        func walk(_ node: NSView, depth: Int) {
            guard depth < 8 else { return }
            for subview in node.subviews {
                if subview.bounds.width > 180, subview.bounds.height > 400 {
                    result.append(subview)
                }
                walk(subview, depth: depth + 1)
            }
        }
        walk(view, depth: 0)
        return result
    }

    private static func dumpMenuAfterLaunch() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            func describe(_ menu: NSMenu, depth: Int) {
                let indent = String(repeating: "  ", count: depth)
                for item in menu.items {
                    let key = item.keyEquivalent.isEmpty ? "" : " [\(item.keyEquivalentModifierMask.display) \(item.keyEquivalent)]"
                    print("\(indent)\(item.isSeparatorItem ? "----" : item.title)\(key)")
                    if let submenu = item.submenu {
                        describe(submenu, depth: depth + 1)
                    }
                }
            }
            if let main = NSApplication.shared.mainMenu {
                print("=== MAIN MENU ===")
                describe(main, depth: 0)
            }
            NSApplication.shared.terminate(nil)
        }
    }
}

private extension NSEvent.ModifierFlags {
    var display: String {
        var parts: [String] = []
        if contains(.control) { parts.append("^") }
        if contains(.option) { parts.append("⌥") }
        if contains(.shift) { parts.append("⇧") }
        if contains(.command) { parts.append("⌘") }
        return parts.joined()
    }
}
#endif
