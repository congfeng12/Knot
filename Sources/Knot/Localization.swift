import Foundation

extension Notification.Name {
    static let knotLanguageDidChange = Notification.Name("knot.languageDidChange")
}

/// The app's language setting is independent of the macOS system language so
/// people can keep Git terminology in English while reading the interface in
/// Chinese (or the other way around).
enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case chinese = "zh-Hans"

    var id: String { rawValue }

    var locale: Locale {
        Locale(identifier: rawValue)
    }

    var displayName: String {
        switch self {
        case .english: return "English"
        case .chinese: return "中文"
        }
    }

    /// First launch follows the system language; an explicit choice in
    /// Settings still wins because it is stored in UserDefaults.
    static var systemDefault: AppLanguage {
        let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
        return preferred.hasPrefix("zh") ? .chinese : .english
    }
}

enum L10n {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var cachedBundles: [String: Bundle] = [:]

    static var current: AppLanguage {
        AppLanguage(
            rawValue: UserDefaults.standard.string(forKey: "settings.appLanguage") ?? ""
        ) ?? .systemDefault
    }

    static func t(_ key: String) -> String {
        bundle(for: current)?.localizedString(forKey: key, value: key, table: nil) ?? key
    }

    static func tFormat(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: t(key), locale: current.locale, arguments: arguments)
    }

    /// Persists the interface language and refreshes bundle caches. SwiftUI's
    /// `@AppStorage` observes the same key, but windows already on screen need
    /// this notification to rebuild their `L10n.t` strings immediately.
    static func setLanguage(_ language: AppLanguage) {
        UserDefaults.standard.set(language.rawValue, forKey: "settings.appLanguage")
        NotificationCenter.default.post(name: .knotLanguageDidChange, object: language)
    }

    private static func bundle(for language: AppLanguage) -> Bundle? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cachedBundles[language.rawValue] { return cached }
        guard
            let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
            let bundle = Bundle(path: path)
        else { return nil }
        cachedBundles[language.rawValue] = bundle
        return bundle
    }
}
