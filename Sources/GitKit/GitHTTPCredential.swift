import Foundation

/// HTTPS Git 认证凭据（用户名与密码/访问令牌）。
public struct GitHTTPCredential: Sendable, Equatable {
    public let username: String
    public let password: String
    /// 仅对提示中包含该主机的远端 URL 提供凭据，避免令牌被其他远端使用。
    public let allowedHost: String?

    public init(username: String, password: String, allowedHost: String? = nil) {
        self.username = username
        self.password = password
        self.allowedHost = allowedHost
    }
}

/// 根据远端地址按需返回 HTTPS Git 凭据；返回 nil 时沿用 Git 默认凭据助手。
public typealias GitCredentialProvider = @Sendable (String) async -> GitHTTPCredential?

/// 全局 Git HTTPS 凭据提供者注册表：所有网络 Git 操作按远端地址按需查询，
/// 避免 Fetch/Pull/Push/Clone 等命令依赖会过期的 credential cache。
public final class GitCredentialRegistry: @unchecked Sendable {
    public static let shared = GitCredentialRegistry()

    private let lock = NSLock()
    private var provider: GitCredentialProvider?

    private init() {}

    public func setProvider(_ provider: GitCredentialProvider?) {
        lock.lock()
        self.provider = provider
        lock.unlock()
    }

    public func credential(for remoteURL: String) async -> GitHTTPCredential? {
        let current: GitCredentialProvider? = {
            lock.lock()
            defer { lock.unlock() }
            return provider
        }()
        guard let current else { return nil }
        return await current(remoteURL)
    }
}

/// 为一次 Git 调用创建临时 `GIT_ASKPASS` 脚本及隔离环境变量，
/// 让关闭了终端交互的 Git 也能安全获取 HTTPS 凭据。
struct GitAskPassEnvironment: Sendable {
    let environment: [String: String]
    private let directory: URL

    static func make(for credential: GitHTTPCredential) throws -> GitAskPassEnvironment {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-askpass-\(UUID().uuidString)", isDirectory: true)
        let scriptURL = directory.appendingPathComponent("askpass.sh")
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let script = """
            #!/bin/sh
            if [ -n "$KNOT_GIT_ASKPASS_HOST" ]; then
              case "$1" in
                *"$KNOT_GIT_ASKPASS_HOST"*) ;;
                *) exit 1 ;;
              esac
            fi
            case "$1" in
              *[Uu]sername*) printf '%s\\n' "$KNOT_GIT_ASKPASS_USERNAME" ;;
              *) printf '%s\\n' "$KNOT_GIT_ASKPASS_PASSWORD" ;;
            esac
            """
            try Data(script.utf8).write(to: scriptURL)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: scriptURL.path
            )
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw GitError.io("无法创建 Git 认证辅助脚本：\(error.localizedDescription)")
        }

        let environment: [String: String] = [
            "GIT_ASKPASS": scriptURL.path,
            "KNOT_GIT_ASKPASS_USERNAME": credential.username,
            "KNOT_GIT_ASKPASS_PASSWORD": credential.password,
            "KNOT_GIT_ASKPASS_HOST": (credential.allowedHost ?? "").lowercased(),
            // 清空 credential.helper，避免命中过期缓存或额外触发系统授权框。
            "GIT_CONFIG_COUNT": "1",
            "GIT_CONFIG_KEY_0": "credential.helper",
            "GIT_CONFIG_VALUE_0": "",
        ]
        return GitAskPassEnvironment(environment: environment, directory: directory)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }
}
