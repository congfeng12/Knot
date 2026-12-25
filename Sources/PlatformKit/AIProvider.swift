import Foundation

/// AI providers supported by Knot's assistant integration. Only these two are
/// wired to real APIs today; the raw values are persisted in UserDefaults so
/// keep them stable.
public enum AIProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case openCodeGo = "opencode-go"
    case deepSeek = "deepseek"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openCodeGo: return "OpenCode GO"
        case .deepSeek: return "DeepSeek 官方"
        }
    }

    public var keyPlaceholder: String {
        switch self {
        case .openCodeGo: return "oc_sk_…"
        case .deepSeek: return "sk-…"
        }
    }

    /// Credential account name under the shared `com.knot.gitclient.ai` namespace.
    public var keychainAccount: String {
        switch self {
        case .openCodeGo: return "opencode-go"
        case .deepSeek: return "deepseek"
        }
    }

    public var defaultModel: String {
        switch self {
        case .openCodeGo: return "kimi-k3"
        case .deepSeek: return "deepseek-flash"
        }
    }
}

public enum AIKeyStoreError: Error, LocalizedError, Sendable {
    case emptyKey

    public var errorDescription: String? {
        switch self {
        case .emptyKey: return "API Key 不能为空。"
        }
    }
}

/// Unified encrypted vault-backed storage for AI provider API keys. Keys never
/// touch UserDefaults, logs or repository files.
public struct AIKeyStore: Sendable {
    public static let serviceName = "com.knot.gitclient.ai"
    /// Legacy account written before multiple providers were supported.
    public static let legacyAccount = "apiKey"
    public static let shared = AIKeyStore()

    private let keychain: KeychainStore

    public init(service: String = AIKeyStore.serviceName) {
        self.keychain = KeychainStore(service: service)
    }

    public func key(for provider: AIProvider) -> String? {
        let raw = keychain.value(for: provider.keychainAccount)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }

    public func readKey(for provider: AIProvider) throws -> String? {
        let raw = try keychain.read(for: provider.keychainAccount)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }

    public func save(_ key: String, for provider: AIProvider) throws {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw AIKeyStoreError.emptyKey }
        try keychain.set(value, for: provider.keychainAccount)
    }

    public func remove(_ provider: AIProvider) {
        keychain.remove(account: provider.keychainAccount)
    }

    public func removeKey(for provider: AIProvider) throws {
        try keychain.removeChecked(account: provider.keychainAccount)
    }

    public func removeAll() {
        keychain.remove(account: Self.legacyAccount)
        for provider in AIProvider.allCases {
            keychain.remove(account: provider.keychainAccount)
        }
    }
}
