import AppKit
import SwiftUI

/// User-selectable application appearance. `system` leaves the choice to
/// macOS; the explicit modes force both the SwiftUI tree and the AppKit
/// window chrome so the titlebar and sidebar follow the same palette.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var title: String {
        switch self {
        case .system: L10n.t("跟随系统")
        case .light: L10n.t("浅色")
        case .dark: L10n.t("深色")
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    static func stored(in defaults: UserDefaults = .standard) -> AppearanceMode {
        AppearanceMode(rawValue: defaults.string(forKey: "settings.appearanceMode") ?? "") ?? .system
    }
}