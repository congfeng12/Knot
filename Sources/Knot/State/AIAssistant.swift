import Foundation
import GitKit
import PlatformKit

/// The places where Knot offers optional AI assistance. The raw value is
/// not persisted; each surface maps to its own `settings.ai.*` toggle.
enum AIAssistSurface: String, CaseIterable, Identifiable {
    case mergeBranch
    case mergeConflict
    case mergePreview
    case branchDetail
    case commitDetail

    var id: String { rawValue }

    var settingKey: String {
        switch self {
        case .mergeBranch: return "settings.ai.mergeBranchAssist"
        case .mergeConflict: return "settings.ai.mergeConflictAssist"
        case .mergePreview: return "settings.ai.mergePreviewAssist"
        case .branchDetail: return "settings.ai.branchDetailAssist"
        case .commitDetail: return "settings.ai.commitDetailAssist"
        }
    }
}

/// Shared access to the persisted AI provider choice and provider keys.
enum AISettings {
    static let providerKey = "settings.ai.provider"
    static let keyStore = AIKeyStore.shared

    static var selectedProvider: AIProvider {
        let raw = UserDefaults.standard.string(forKey: providerKey) ?? ""
        return AIProvider(rawValue: raw) ?? .openCodeGo
    }

    static func apiKey(for provider: AIProvider) -> String? {
        keyStore.key(for: provider)
    }

    static func isAssistEnabled(_ surface: AIAssistSurface) -> Bool {
        UserDefaults.standard.bool(forKey: surface.settingKey)
    }
}

/// A prepared system + user prompt pair for an AI call.
struct AIPrompt: Sendable {
    let system: String
    let user: String
}

/// Runs one AI assistance request at a time on the main actor. Cancelling or
/// dismissing the surface calls `reset()` so stale responses never overwrite a
/// newer request.
/// Observable key availability shared by every AI-affordance badge. A dialog
/// is only "AI enabled" when the matching toggle is on AND the selected
/// provider has a bound API key in the Keychain.
@MainActor
final class AIAssistAvailability: ObservableObject {
    static let shared = AIAssistAvailability()

    @Published private(set) var hasUsableKey: Bool = false
    private var refreshGeneration = 0
    private var refreshTask: Task<Void, Never>?

    private init() {
        refresh()
    }

    /// Reads the selected provider's Keychain item off the main actor so a
    /// locked/authorization-prompting keychain cannot freeze the UI.
    func refresh() {
        refreshGeneration &+= 1
        let generation = refreshGeneration
        refreshTask?.cancel()
        #if DEBUG
        // UI review launches can opt into an interactive AI preview without
        // touching the developer's real Keychain item.
        if DebugFlags.isOn("KNOT_PREVIEW_AI_KEY") {
            refreshTask = nil
            hasUsableKey = true
            return
        }
        #endif
        let provider = AISettings.selectedProvider
        let task = Task.detached(priority: .utility) { [weak self] in
            let hasKey: Bool
            do {
                hasKey = try AISettings.keyStore.readKey(for: provider) != nil
            } catch {
                hasKey = false
            }
            await MainActor.run { [weak self] in
                guard let self, self.refreshGeneration == generation else { return }
                self.hasUsableKey = hasKey
                self.refreshTask = nil
            }
        }
        refreshTask = task
    }
}

@MainActor
final class AIAssistController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        case success(String)
        case failure(String)
    }

    @Published private(set) var phase: Phase = .idle
    private var task: Task<Void, Never>?
    private var generation = 0

    var isLoading: Bool { phase == .loading }

    var resultText: String? {
        if case .success(let text) = phase { return text }
        return nil
    }

    func reset() {
        generation &+= 1
        task?.cancel()
        task = nil
        phase = .idle
    }

    /// Runs a prompt prepared asynchronously (for example a Git diff query)
    /// followed by the configured provider's chat completion.
    func run(
        provider: AIProvider = AISettings.selectedProvider,
        prepare: @escaping @Sendable () async throws -> AIPrompt
    ) {
        generation &+= 1
        let requestGeneration = generation
        task?.cancel()
        phase = .loading
        // Build prompts, fetch Git diffs and call the network off the main
        // actor so large diffs never freeze the sheet while AI is analyzing.
        task = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                guard let key = AISettings.apiKey(for: provider) else {
                    throw AIError.missingKey
                }
                try Task.checkCancellation()
                let prompt = try await prepare()
                try Task.checkCancellation()
                let result = try await AIClient.chat(
                    provider: provider,
                    apiKey: key,
                    systemPrompt: prompt.system,
                    userPrompt: prompt.user
                )
                try Task.checkCancellation()
                if provider == .deepSeek, let usage = result.usage {
                    _ = DeepSeekUsageLedger().record(model: result.model, usage: usage)
                }
                let message = result.text
                await MainActor.run { [weak self] in
                    guard let self, self.generation == requestGeneration else { return }
                    self.phase = .success(message)
                }
            } catch is CancellationError {
                return
            } catch {
                let failure = SecretRedactor.redact(error.localizedDescription)
                await MainActor.run { [weak self] in
                    guard let self, self.generation == requestGeneration else { return }
                    self.phase = .failure(failure)
                }
            }
        }
    }
}
