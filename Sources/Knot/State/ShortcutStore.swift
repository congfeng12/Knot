import AppKit
import Combine
import Foundation
import SwiftUI

// MARK: - Actions

/// Every app-defined menu/operation shortcut. All start unset: the app ships
/// with no default keyboard shortcuts until the user records one in Settings.
enum ShortcutAction: String, CaseIterable, Identifiable {
    // Global
    case quickAction
    case fetch
    case pull
    case push
    case refreshRepository
    case openRepository
    case switchRepository
    case openInFinder
    case closeRepository
    case showHome
    case newTab
    case closeTab

    // Repository / changes / view
    case changes
    case history
    case newBranch
    case commit
    case commitAndPush
    case copyBranchName
    case stageAll
    case unstageAll
    case discardAll
    case showWholeFile
    case toggleSideBySide
    case stash
    case popStash

    var id: String { rawValue }

    static let globalActions: [ShortcutAction] = [
        .quickAction,
        .fetch,
        .pull,
        .push,
        .refreshRepository,
        .openRepository,
        .switchRepository,
        .openInFinder,
        .closeRepository,
        .showHome,
        .newTab,
        .closeTab,
    ]

    static let repositoryActions: [ShortcutAction] = [
        .changes,
        .history,
        .newBranch,
        .commit,
        .commitAndPush,
        .copyBranchName,
        .stageAll,
        .unstageAll,
        .discardAll,
        .showWholeFile,
        .toggleSideBySide,
        .stash,
        .popStash,
    ]

    /// English localization key used by both the menu and the Settings pane.
    var title: String {
        switch self {
        case .quickAction: return "Quick action"
        case .fetch: return "Fetch"
        case .pull: return "Pull"
        case .push: return "Push"
        case .refreshRepository: return "Refresh repository"
        case .openRepository: return "Open…"
        case .switchRepository: return "Switch repository…"
        case .openInFinder: return "Open in Finder"
        case .closeRepository: return "Close"
        case .showHome: return "Show Home"
        case .newTab: return "New Tab"
        case .closeTab: return "Close Tab"
        case .changes: return "Changes"
        case .history: return "History"
        case .newBranch: return "New branch"
        case .commit: return "Commit"
        case .commitAndPush: return "Commit and push"
        case .copyBranchName: return "Copy branch name"
        case .stageAll: return "Stage all changes"
        case .unstageAll: return "Unstage all changes"
        case .discardAll: return "Discard all changes"
        case .showWholeFile: return "Show whole file"
        case .toggleSideBySide: return "Toggle side by side diff"
        case .stash: return "Stash"
        case .popStash: return "Pop stash"
        }
    }
}

// MARK: - Shortcut model

/// A recorded key + modifier combination. The key is normalized to a lowercased
/// ANSI key code name (for example `"f"`, `"1"`, `"return"`), independent of
/// whether Shift was held when it was recorded.
struct KeyShortcut: Codable, Hashable {
    let key: String
    let command: Bool
    let shift: Bool
    let option: Bool
    let control: Bool

    init(key: String, command: Bool, shift: Bool, option: Bool, control: Bool) {
        self.key = key
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard let key = Self.key(for: event) else { return nil }
        let hasActionModifier = flags.contains(.command)
            || flags.contains(.option)
            || flags.contains(.control)
        guard hasActionModifier || Self.isFunctionKey(key) else { return nil }
        self.init(
            key: key,
            command: flags.contains(.command),
            shift: flags.contains(.shift),
            option: flags.contains(.option),
            control: flags.contains(.control)
        )
    }

    var displayTokens: [String] {
        var tokens: [String] = []
        if control { tokens.append("⌃") }
        if option { tokens.append("⌥") }
        if shift { tokens.append("⇧") }
        if command { tokens.append("⌘") }
        tokens.append(Self.keyLabel(for: key))
        return tokens
    }

    var displayString: String {
        displayTokens.joined()
    }

    var keyEquivalent: KeyEquivalent? {
        switch key {
        case "return": return .return
        case "tab": return .tab
        case "space": return .space
        case "delete": return .delete
        case "forwardDelete": return .deleteForward
        case "leftArrow": return .leftArrow
        case "rightArrow": return .rightArrow
        case "upArrow": return .upArrow
        case "downArrow": return .downArrow
        case "home": return .home
        case "end": return .end
        case "pageUp": return .pageUp
        case "pageDown": return .pageDown
        default:
            if let functionIndex = Self.functionKeyIndex(key) {
                guard let scalar = UnicodeScalar(0xF704 + functionIndex) else { return nil }
                return KeyEquivalent(Character(String(scalar)))
            }
            guard key.count == 1, let character = key.first else { return nil }
            return KeyEquivalent(character)
        }
    }

    var eventModifiers: EventModifiers {
        var modifiers: EventModifiers = []
        if command { modifiers.insert(.command) }
        if shift { modifiers.insert(.shift) }
        if option { modifiers.insert(.option) }
        if control { modifiers.insert(.control) }
        return modifiers
    }

    // MARK: Event mapping

    private static let keyCodeMap: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x",
        8: "c", 9: "v", 11: "b", 12: "q", 13: "w", 14: "e", 15: "r",
        16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
        23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p", 37: "l",
        38: "j", 39: "'", 40: "k", 41: ";", 42: "\\", 43: ",", 44: "/",
        45: "n", 46: ".", 47: "m", 50: "`",
    ]

    private static let specialKeyCodeMap: [UInt16: String] = [
        36: "return", 48: "tab", 49: "space", 51: "delete", 117: "forwardDelete",
        115: "home", 119: "end", 116: "pageUp", 121: "pageDown",
        123: "leftArrow", 124: "rightArrow", 125: "downArrow", 126: "upArrow",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6",
        98: "f7", 100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12",
        105: "f13", 107: "f14", 113: "f15",
    ]

    private static func key(for event: NSEvent) -> String? {
        if let mapped = keyCodeMap[event.keyCode] {
            return mapped
        }
        if let special = specialKeyCodeMap[event.keyCode] {
            return special
        }
        // Modifier-only key events and Escape are handled by the recorder.
        if (54...63).contains(event.keyCode) || event.keyCode == 53 {
            return nil
        }
        guard let characters = event.charactersIgnoringModifiers?.lowercased(),
              characters.count == 1,
              let scalar = characters.unicodeScalars.first,
              scalar.value >= 32,
              scalar.value != 127 else {
            return nil
        }
        return characters
    }

    private static func keyLabel(for key: String) -> String {
        switch key {
        case "return": return "↩"
        case "tab": return "⇥"
        case "space": return "Space"
        case "delete": return "⌫"
        case "forwardDelete": return "⌦"
        case "leftArrow": return "←"
        case "rightArrow": return "→"
        case "upArrow": return "↑"
        case "downArrow": return "↓"
        case "home": return "↖"
        case "end": return "↘"
        case "pageUp": return "⇞"
        case "pageDown": return "⇟"
        default:
            if let functionIndex = functionKeyIndex(key) {
                return "F\(functionIndex + 1)"
            }
            return key.uppercased()
        }
    }

    private static func isFunctionKey(_ key: String) -> Bool {
        functionKeyIndex(key) != nil
    }

    private static func functionKeyIndex(_ key: String) -> Int? {
        guard key.hasPrefix("f"), let index = Int(key.dropFirst()), (1...15).contains(index) else {
            return nil
        }
        return index - 1
    }
}

// MARK: - Store

/// Persists user-recorded shortcuts. An empty dictionary means the default:
/// no keyboard shortcut is assigned to any operation.
@MainActor
final class ShortcutStore: ObservableObject {
    static let storageKey = "settings.customShortcuts"

    @Published private(set) var bindings: [ShortcutAction: KeyShortcut] = [:]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.load()
    }

    func shortcut(for action: ShortcutAction) -> KeyShortcut? {
        bindings[action]
    }

    /// Records a shortcut, clearing the same combination from any other action
    /// so two menu items never compete for one key equivalent.
    func set(_ shortcut: KeyShortcut?, for action: ShortcutAction) {
        var updated = bindings
        if let shortcut {
            for (otherAction, otherShortcut) in updated
            where otherAction != action && otherShortcut == shortcut {
                updated.removeValue(forKey: otherAction)
            }
            updated[action] = shortcut
        } else {
            updated.removeValue(forKey: action)
        }
        guard updated != bindings else { return }
        bindings = updated
        self.persist()
    }

    func reset() {
        bindings = [:]
        defaults.removeObject(forKey: Self.storageKey)
    }

    private func load() {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([String: KeyShortcut].self, from: data) else {
            return
        }
        var loaded: [ShortcutAction: KeyShortcut] = [:]
        for (rawAction, shortcut) in decoded {
            if let action = ShortcutAction(rawValue: rawAction) {
                loaded[action] = shortcut
            }
        }
        bindings = loaded
    }

    private func persist() {
        let encoded = Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(encoded) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

// MARK: - Recorder

/// Captures the next key-down event while a Settings shortcut row is active.
/// Escape cancels, Delete/Backspace clears the shortcut.
@MainActor
final class ShortcutRecorder: ObservableObject {
    @Published private(set) var recordingAction: ShortcutAction?
    @Published private(set) var message: String?
    var onRecord: ((ShortcutAction, KeyShortcut?) -> Void)?

    private var monitor: Any?

    func toggle(_ action: ShortcutAction) {
        if recordingAction == action {
            self.stop()
        } else {
            self.start(action)
        }
    }

    func start(_ action: ShortcutAction) {
        self.stop()
        message = nil
        recordingAction = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recordingAction != nil else { return event }
            self.handle(event)
            return nil
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        recordingAction = nil
    }

    private func handle(_ event: NSEvent) {
        guard let action = recordingAction else { return }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.keyCode == 53, flags.isEmpty {
            self.stop()
            return
        }
        if (event.keyCode == 51 || event.keyCode == 117), flags.isEmpty {
            onRecord?(action, nil)
            self.stop()
            return
        }
        guard let shortcut = KeyShortcut(event: event) else {
            message = L10n.t("请按下包含 ⌘、⌥ 或 ⌃ 的快捷键")
            return
        }
        onRecord?(action, shortcut)
        self.stop()
    }
}

// MARK: - Menu modifier

extension View {
    /// Applies a menu keyboard shortcut only when one is configured. With no
    /// shortcut the view stays untouched, so the command has no key equivalent.
    @ViewBuilder
    func knotKeyboardShortcut(_ shortcut: KeyShortcut?) -> some View {
        if let shortcut, let keyEquivalent = shortcut.keyEquivalent {
            self.keyboardShortcut(keyEquivalent, modifiers: shortcut.eventModifiers)
        } else {
            self
        }
    }
}
