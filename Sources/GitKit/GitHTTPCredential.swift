import Foundation

/// HTTPS Git 认证凭据（用户名与密码/访问令牌）。
public struct GitHTTPCredential: Sendable, Equatable {
    public let username: String
    public let password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

/// 根据远端地址按需返回 HTTPS Git 凭据；返回 nil 时沿用 Git 默认凭据助手。
public typealias GitCredentialProvider = @Sendable (String) async -> GitHTTPCredential?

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
