import Foundation

/// 测试环境发布任务并发配置。
enum TestEnvironmentReleaseSettings {
    static let concurrencyKey = "settings.release.testEnvironmentConcurrency"
    static let minimumConcurrency = 1
    static let maximumConcurrency = 8
    static let defaultConcurrency = 2
    static let durationEstimatesKey = "settings.release.testEnvironmentDurationEstimates"
    static let persistedTasksKey = "settings.release.testEnvironmentPersistedTasks"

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
