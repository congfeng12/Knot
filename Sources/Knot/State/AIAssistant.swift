import Foundation
import GitKit
import PlatformKit

/// The four places where Knot offers optional AI assistance. The raw value is
/// not persisted; each surface maps to its own `settings.ai.*` toggle.
enum AIAssistSurface: String, CaseIterable, Identifiable {
    case mergeBranch
    case mergePreview
    case branchDetail
    case commitDetail

    var id: String { rawValue }

    var settingKey: String {
        switch self {
        case .mergeBranch: return "settings.ai.mergeBranchAssist"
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
        task = Task { [weak self] in
            do {
                let prompt = try await prepare()
                guard let key = AISettings.apiKey(for: provider) else {
                    throw AIError.missingKey
                }
                let result = try await AIClient.chat(
                    provider: provider,
                    apiKey: key,
                    systemPrompt: prompt.system,
                    userPrompt: prompt.user
                )
                guard !Task.isCancelled else { return }
                if provider == .deepSeek, let usage = result.usage {
                    _ = DeepSeekUsageLedger().record(model: result.model, usage: usage)
                }
                guard let self, self.generation == requestGeneration else { return }
                self.phase = .success(result.text)
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == requestGeneration else { return }
                self.phase = .failure(SecretRedactor.redact(error.localizedDescription))
            }
        }
    }
}
