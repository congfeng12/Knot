import Foundation

/// 全局共享的发布监控服务配置存储（Drone / Argo CD）。
/// 配置不再跟随单个项目，所有项目在发布流程节点中自由引用同一份服务配置。
public enum ReleaseIntegrationConfigurationStore {
    public static let droneStorageKey = "settings.release.sharedDroneConfigurations"
    public static let argoCDStorageKey = "settings.release.sharedArgoCDConfigurations"
    public static let migrationKey = "settings.release.sharedIntegrationConfigurationsMigrated"

    public static func loadDroneConfigurations(
        defaults: UserDefaults = .standard
    ) -> [ReleaseDroneConfiguration] {
        guard let data = defaults.data(forKey: droneStorageKey),
              let configs = try? JSONDecoder().decode([ReleaseDroneConfiguration].self, from: data)
        else { return [] }
        return configs
    }

    public static func saveDroneConfigurations(
        _ configurations: [ReleaseDroneConfiguration],
        defaults: UserDefaults = .standard
    ) {
        guard let data = try? JSONEncoder().encode(configurations) else { return }
        defaults.set(data, forKey: droneStorageKey)
    }

    public static func loadArgoCDConfigurations(
        defaults: UserDefaults = .standard
    ) -> [ReleaseArgoCDConfiguration] {
        guard let data = defaults.data(forKey: argoCDStorageKey),
              let configs = try? JSONDecoder().decode([ReleaseArgoCDConfiguration].self, from: data)
        else { return [] }
        return configs
    }

    public static func saveArgoCDConfigurations(
        _ configurations: [ReleaseArgoCDConfiguration],
        defaults: UserDefaults = .standard
    ) {
        guard let data = try? JSONEncoder().encode(configurations) else { return }
        defaults.set(data, forKey: argoCDStorageKey)
    }

    /// 读取指定 ID 的 Drone 配置；未完成旧数据迁移前兼容项目内旧配置。
    public static func resolveDrone(
        id: UUID?,
        profile: ReleaseProjectProfile,
        defaults: UserDefaults = .standard
    ) -> ReleaseDroneConfiguration? {
        let configs = loadDroneConfigurations(defaults: defaults)
        if let id {
            if let found = configs.first(where: { $0.id == id }) { return found }
        } else if let first = configs.first {
            return first
        }
        guard !defaults.bool(forKey: migrationKey) else { return nil }
        if let id {
            return profile.droneConfigurations.first(where: { $0.id == id })
        }
        return profile.droneConfigurations.first
    }

    /// 读取指定 ID 的 Argo CD 配置；未完成旧数据迁移前兼容项目内旧配置。
    public static func resolveArgoCD(
        id: UUID?,
        profile: ReleaseProjectProfile,
        defaults: UserDefaults = .standard
    ) -> ReleaseArgoCDConfiguration? {
        let configs = loadArgoCDConfigurations(defaults: defaults)
        if let id {
            if let found = configs.first(where: { $0.id == id }) { return found }
        } else if let first = configs.first {
            return first
        }
        guard !defaults.bool(forKey: migrationKey) else { return nil }
        if let id {
            return profile.argoCDConfigurations.first(where: { $0.id == id })
        }
        return profile.argoCDConfigurations.first
    }
}
