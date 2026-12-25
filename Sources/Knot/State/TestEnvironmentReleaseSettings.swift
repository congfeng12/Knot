import Foundation
import PlatformKit

/// 测试环境发布任务并发与 Drone 等待超时配置。
enum TestEnvironmentReleaseSettings {
    static let concurrencyKey = "settings.release.testEnvironmentConcurrency"
    static let minimumConcurrency = 1
    static let maximumConcurrency = 8
    static let defaultConcurrency = 2
    static let durationEstimatesKey = "settings.release.testEnvironmentDurationEstimates"
    static let persistedTasksKey = "settings.release.testEnvironmentPersistedTasks"

    static let droneWaitTimeoutMinutesKey = DroneWaitTimeoutSettings.minutesKey
    static let defaultDroneWaitTimeoutMinutes = DroneWaitTimeoutSettings.defaultMinutes
    static let maximumDroneWaitTimeoutMinutes = DroneWaitTimeoutSettings.maximumMinutes

    static func normalized(_ value: Int) -> Int {
        min(max(value, minimumConcurrency), maximumConcurrency)
    }

    static func currentConcurrency(from defaults: UserDefaults = .standard) -> Int {
        guard defaults.object(forKey: concurrencyKey) != nil else {
            return defaultConcurrency
        }
        return normalized(defaults.integer(forKey: concurrencyKey))
    }

    /// 0 表示无限等待；大于 0 表示最大等待分钟数。
    static func normalizedDroneWaitTimeoutMinutes(_ value: Int) -> Int {
        DroneWaitTimeoutSettings.normalizedMinutes(value)
    }

    /// 返回 Drone 等待最大时长（秒）；nil 表示无限等待，不设置超时。
    static func currentDroneWaitTimeout(from defaults: UserDefaults = .standard) -> TimeInterval? {
        DroneWaitTimeoutSettings.waitTimeout(from: defaults)
    }
}
