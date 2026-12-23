import Foundation

/// 提交作者身份。姓名与邮箱允许单独缺失，便于合并本地配置和令牌账号信息。
public struct GitAuthorIdentity: Sendable, Equatable {
    public let name: String?
    public let email: String?

    public init(name: String? = nil, email: String? = nil) {
        self.name = Self.normalized(name)
        self.email = Self.normalized(email)
    }

    public var isEmpty: Bool {
        name == nil && email == nil
    }

    /// 使用另一个身份补齐当前缺失的字段，已有值保持不变。
    public func fillingMissing(from fallback: GitAuthorIdentity) -> GitAuthorIdentity {
        GitAuthorIdentity(
            name: name ?? fallback.name,
            email: email ?? fallback.email
        )
    }

    private static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

public extension GitRepository {
    /// 读取当前仓库的 `.git/config` 局部身份（不包含全局配置）。
    func localAuthorIdentity() async -> GitAuthorIdentity {
        let name = try? await output(["config", "--local", "--get", "user.name"])
        let email = try? await output(["config", "--local", "--get", "user.email"])
        return GitAuthorIdentity(name: name, email: email)
    }

    /// 读取当前仓库生效的 Git 身份（按 local → global → system 解析）。
    func configuredAuthorIdentity() async -> GitAuthorIdentity {
        let name = try? await output(["config", "--get", "user.name"])
        let email = try? await output(["config", "--get", "user.email"])
        return GitAuthorIdentity(name: name, email: email)
    }

    /// 读取全局 Git 身份字段；用于没有打开仓库时的身份获取。
    static func globalAuthorIdentity(using executor: GitExecutor) async -> GitAuthorIdentity {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let name = await globalConfigValue("user.name", using: executor, in: home)
        let email = await globalConfigValue("user.email", using: executor, in: home)
        return GitAuthorIdentity(name: name, email: email)
    }

    private static func globalConfigValue(
        _ key: String,
        using executor: GitExecutor,
        in home: URL
    ) async -> String? {
        guard let result = try? await executor.run(
            ["config", "--global", "--get", key],
            in: home
        ), result.exitCode == 0 else {
            return nil
        }
        return result.stdoutString
    }
}
