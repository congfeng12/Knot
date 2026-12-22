import Foundation
import GitKit

/// 合并代码评审引用分析（拓扑图/引用树）并发度设置。
enum ReferenceAnalysisSettings {
    static let concurrencyKey = "settings.referenceAnalysis.concurrency"
    static let minimumConcurrency = ReferenceAnalysisConcurrency.minimumValue
    static let maximumConcurrency = ReferenceAnalysisConcurrency.maximumValue
    static let defaultConcurrency = ReferenceAnalysisConcurrency.defaultValue

    static func normalized(_ value: Int) -> Int {
        min(max(value, minimumConcurrency), maximumConcurrency)
    }

    static func currentConcurrency(from defaults: UserDefaults = .standard) -> Int {
        guard defaults.object(forKey: concurrencyKey) != nil else {
            return defaultConcurrency
        }
        return normalized(defaults.integer(forKey: concurrencyKey))
    }
}
