import Foundation
import GitKit
import PlatformKit

/// 发布流程合并冲突时自动调用 AI 合并代码协助。
/// 仅当用户开启「合并代码协助」且当前 AI 服务商已保存可用 Key 时生效。
enum ReleaseAIConflictResolver {
    static func resolver(operation: String) -> GitConflictResolver? {
        guard AISettings.isAssistEnabled(.mergeConflict) else { return nil }
        let provider = AISettings.selectedProvider
        guard let key = AISettings.apiKey(for: provider), !key.isEmpty else { return nil }

        return { file in
            let prompt = AIPromptBuilder.mergeConflictPrompt(
                path: file.path,
                operation: operation,
                content: file.content
            )
            do {
                let result = try await AIClient.chat(
                    provider: provider,
                    apiKey: key,
                    systemPrompt: prompt.system,
                    userPrompt: prompt.user
                )
                if provider == .deepSeek, let usage = result.usage {
                    _ = DeepSeekUsageLedger().record(model: result.model, usage: usage)
                }
                let parsed = AIResolvedConflictSuggestionParser.parse(result.text)
                guard let resolved = parsed.resolvedContent,
                      !resolved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !ConflictMarkerScanner.containsMarkers(in: resolved) else {
                    return nil
                }
                return resolved
            } catch {
                return nil
            }
        }
    }
}
