import Foundation

/// Drone 构建等待最大时长配置；0 表示无限等待，不设置超时。
public enum DroneWaitTimeoutSettings {
    public static let minutesKey = "settings.release.droneWaitTimeoutMinutes"
    public static let defaultMinutes = 0
    public static let maximumMinutes = 7 * 24 * 60

    public static func normalizedMinutes(_ value: Int) -> Int {
        min(max(value, 0), maximumMinutes)
    }

    /// 返回最大等待秒数；nil 表示无限等待。
    public static func waitTimeout(from defaults: UserDefaults = .standard) -> TimeInterval? {
        guard defaults.object(forKey: minutesKey) != nil else { return nil }
        let minutes = normalizedMinutes(defaults.integer(forKey: minutesKey))
        return minutes > 0 ? TimeInterval(minutes * 60) : nil
    }
}
