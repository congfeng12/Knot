import Foundation

/// Drone / Argo CD 访问令牌的全局共享身份。
///
/// 配置本身按项目保存，令牌按服务地址跨项目复用：不同项目引用同一 Drone
/// 或 Argo CD 服务地址时，只需要保存一次令牌。
public enum ReleaseIntegrationCredentialScope {
    /// Drone 服务地址归一化：仅保留协议、主机、端口（与 Drone API 基地址一致）。
    public static func normalizedDroneServerURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        var base = URLComponents()
        base.scheme = scheme
        base.host = host.lowercased()
        base.port = components.port
        return base.url
    }

    /// Argo CD 服务地址归一化：保留部署路径（可能部署在子路径下），去掉尾部斜杠。
    public static func normalizedArgoCDServerURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        var base = URLComponents()
        base.scheme = scheme
        base.host = host.lowercased()
        base.port = components.port
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        base.path = path
        return base.url
    }

    /// Drone 令牌的共享账户名：同一服务地址的所有项目/配置共用。
    public static func droneTokenAccount(serverURL: String) -> String? {
        guard let normalized = normalizedDroneServerURL(serverURL) else { return nil }
        return "server.\(normalized.absoluteString)"
    }

    /// Argo CD 令牌的共享账户名：同一服务地址（含部署路径）的所有项目/配置共用。
    public static func argoCDTokenAccount(serverURL: String) -> String? {
        guard let normalized = normalizedArgoCDServerURL(serverURL) else { return nil }
        return "server.\(normalized.absoluteString)"
    }
}
