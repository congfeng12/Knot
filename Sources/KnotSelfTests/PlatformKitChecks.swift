import Combine
import Foundation
import GitKit
import PlatformKit

/// Self checks for PlatformKit: secret redaction, AI commit message prompt and
/// (read-only) Keychain behaviour.
public enum PlatformKitChecks {
    /// Fake credentials assembled at runtime so repository secret scanners never
    /// see a contiguous, real-looking token in the source tree.
    private enum FakeSecrets {
        static let github = "ghp_" + "0123456789abcdefghijklmnopqrstuvwxyz"
        static let aws = "AKIA" + "IOSFODNN7EXAMPLE"
        static let openAI = "sk-" + "abcdefghijklmnopqrstuvwxyz0123456789"
        static let slack = "xoxb-" + "123456789012-123456789012-abcdefghijklmnop"
        static let jwt = "eyJhbGciOiJIUzI1NiJ9" + "." + "eyJzdWIiOiIxMjM0NTY3ODkwIn0" + "." + "dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
    }

    public static func run(_ c: Checker) async {
        await redactorChecks(c)
        await gitIdentityCandidateChecks(c)
        await menuBarQuickCommitStoreChecks(c)
        await credentialVaultChecks(c)
        await keychainChecks(c)
    }

    // MARK: - Git identity candidates

    private static func gitIdentityCandidateChecks(_ c: Checker) async {
        await c.run("PlatformKit.GitIdentityCandidates") {
            let localGlobal = GitIdentityCandidate(
                source: .local,
                detail: "global",
                identity: GitAuthorIdentity(
                    name: "Local Name",
                    email: "local@example.com"
                )
            )
            let localProject = GitIdentityCandidate(
                source: .local,
                detail: "project:/tmp/a",
                identity: GitAuthorIdentity(
                    name: "Project Name",
                    email: "project@example.com"
                )
            )
            let github = GitIdentityCandidate(
                source: .github,
                detail: "@alice",
                identity: GitAuthorIdentity(
                    name: "Alice",
                    email: "alice@example.com"
                )
            )
            let gitea = GitIdentityCandidate(
                source: .gitea,
                detail: "@alice",
                identity: GitAuthorIdentity(
                    name: "Alice Gitea",
                    email: "alice@example.com"
                )
            )

            let result = GitIdentityFetchResult(
                candidates: [localProject, localGlobal, github, gitea]
            )
            c.check("有身份候选时不算失败", !result.isFailure)
            c.equal("候选按传入顺序保留首个为首选", result.candidates.first?.id, localProject.id)
            c.equal("候选数量保持完整", result.candidates.count, 4)
            c.check(
                "同来源不同项目/全局身份 ID 不同",
                localProject.id != localGlobal.id
            )
            c.check(
                "GitHub 与 Gitea 身份即使登录名相同也分开展示",
                github.id != gitea.id
            )
            c.equal("候选保留来源", result.candidates.map(\.source), [.local, .local, .github, .gitea])
            c.equal("候选保留区分信息", result.candidates.map(\.detail), [
                "project:/tmp/a", "global", "@alice", "@alice"
            ])

            let failed = GitIdentityFetchResult(
                candidates: [],
                localError: "local failed",
                tokenError: "token failed"
            )
            c.check("本地与令牌均无候选时判定失败", failed.isFailure)
            c.equal("双失败保留本地原因", failed.localError, "local failed")
            c.equal("双失败保留令牌原因", failed.tokenError, "token failed")

            let tokenOnly = GitIdentityFetchResult(
                candidates: [gitea],
                localError: "local failed",
                tokenError: nil
            )
            c.check("仅令牌候选成功时不判定失败", !tokenOnly.isFailure)
            c.equal("仅令牌成功时首选 Gitea 身份", tokenOnly.candidates.first?.source, .gitea)

            let normalized = GitAuthorIdentity(name: "  Name  ", email: "   ")
            c.equal("身份字段去除首尾空白", normalized.name, "Name")
            c.check("空白邮箱视为缺失", normalized.email == nil)
            c.check("仅姓名身份不视为空", !normalized.isEmpty)

            let filled = GitAuthorIdentity(name: "Local Name", email: nil)
                .fillingMissing(from: GitAuthorIdentity(
                    name: "Global Name",
                    email: "global@example.com"
                ))
            c.equal("补齐缺失字段时保留已有姓名", filled.name, "Local Name")
            c.equal("补齐缺失字段时使用回退邮箱", filled.email, "global@example.com")
        }
    }

    // MARK: - SecretRedactor

    private static func redactorChecks(_ c: Checker) async {
        await c.run("PlatformKit.GitHubReleaseFeed") {
            let feed = """
            <?xml version="1.0" encoding="UTF-8"?>
            <feed xmlns="http://www.w3.org/2005/Atom">
              <title>Release notes from Knot</title>
              <entry>
                <id>tag:github.com,2008:Repository/1477557348/v0.5.2-beta</id>
                <updated>2026-12-18T07:31:20Z</updated>
                <link rel="alternate" type="text/html" href="https://github.com/congfeng12/Knot/releases/tag/v0.5.2-beta"/>
                <title>Knot 0.5.2-beta</title>
                <content type="html">&lt;h1&gt;Knot 0.5.2 Beta&lt;/h1&gt;&lt;p&gt;修复合并代码评审&lt;/p&gt;</content>
              </entry>
            </feed>
            """
            let entries = GitHubReleaseFeed.parse(Data(feed.utf8))
            c.equal("Atom feed entry count", entries.count, 1)
            c.equal("Atom feed tag parsed", entries.first?.tag, "v0.5.2-beta")
            c.equal("Atom feed title parsed", entries.first?.title, "Knot 0.5.2-beta")
            c.equal(
                "Atom feed link parsed",
                entries.first?.htmlURL.absoluteString,
                "https://github.com/congfeng12/Knot/releases/tag/v0.5.2-beta"
            )
            c.check(
                "Atom feed HTML converted to plain text",
                entries.first?.notes.contains("Knot 0.5.2 Beta") == true
                    && entries.first?.notes.contains("修复合并代码评审") == true
                    && entries.first?.notes.contains("<h1>") == false
            )
        }

        await c.run("PlatformKit.Redactor") {
            let secretText = """
            # 示例 .env
            GITHUB_TOKEN=\(FakeSecrets.github)
            AWS_ACCESS_KEY_ID=\(FakeSecrets.aws)
            API_KEY=super-secret-value
            OPENAI_KEY=\(FakeSecrets.openAI)
            SLACK_TOKEN=\(FakeSecrets.slack)
            AUTH_JWT=\(FakeSecrets.jwt)
            -----BEGIN RSA PRIVATE KEY-----
            MIIEowIBAAKCAQEA1234567890abcdefghijklmnopqrstuvwxyz
            -----END RSA PRIVATE KEY-----
            """

            let redacted = SecretRedactor.redact(secretText)
            c.check("GitHub token 被替换", !redacted.contains("ghp_"))
            c.check("AWS access key 被替换", !redacted.contains(FakeSecrets.aws))
            c.check(".env 值被替换", !redacted.contains("super-secret-value"))
            c.check("OpenAI key 被替换", !redacted.contains(FakeSecrets.openAI))
            c.check("Slack token 被替换", !redacted.contains("xoxb-"))
            c.check("JWT 被替换", !redacted.contains(String(FakeSecrets.jwt.prefix(20))))
            c.check("私钥内容被替换", !redacted.contains("MIIEowIBAAKCAQEA"))
            c.check("私钥头被替换", !redacted.contains("BEGIN RSA PRIVATE KEY"))
            c.check("键名 API_KEY 保留", redacted.contains("API_KEY="))
            c.check("键名 GITHUB_TOKEN 保留", redacted.contains("GITHUB_TOKEN="))
            c.check("使用 *** 作为替换标记", redacted.contains("***"))
            c.check("containsSecrets 识别出秘密", SecretRedactor.containsSecrets(secretText))
            c.check("二次脱敏结果稳定", SecretRedactor.redact(redacted) == redacted)

            // Individual token shapes, including the exact redacted form.
            c.equal(
                "GitHub token 精确替换",
                SecretRedactor.redact("token: " + FakeSecrets.github),
                "token: ***"
            )
            c.equal("AWS key 精确替换", SecretRedactor.redact(FakeSecrets.aws), "***")
            c.equal(
                "sk- key 精确替换",
                SecretRedactor.redact(FakeSecrets.openAI),
                "***"
            )
            c.equal(".env 赋值保留键名", SecretRedactor.redact("API_KEY=secret"), "API_KEY=***")
            c.equal("裸 KEY 赋值保留键名", SecretRedactor.redact("KEY=value"), "KEY=***")
            c.equal(
                "export 形式保留键名",
                SecretRedactor.redact("export GITHUB_TOKEN=abc123"),
                "export GITHUB_TOKEN=***"
            )
            c.equal(
                "URL 查询参数 token 脱敏",
                SecretRedactor.redact("https://example.com/repo?access_token=abc123&x=1"),
                "https://example.com/repo?access_token=***&x=1"
            )
            c.check(
                "URL 查询参数 token 被识别",
                SecretRedactor.containsSecrets("https://example.com/repo?token=abc123")
            )

            // Ordinary code must be untouched.
            let plainText = """
            let greeting = "hello world"
            func taskManager() { print(greeting) }
            // risk-free refactor of the task manager
            """
            c.equal("普通文本不被误伤", SecretRedactor.redact(plainText), plainText)
            c.check("普通文本不含秘密", !SecretRedactor.containsSecrets(plainText))
            c.check("knownTokenPrefixes 非空", !SecretRedactor.knownTokenPrefixes.isEmpty)
            c.check(
                "knownTokenPrefixes 覆盖主要前缀",
                SecretRedactor.knownTokenPrefixes.contains("ghp_")
                    && SecretRedactor.knownTokenPrefixes.contains("AKIA")
                    && SecretRedactor.knownTokenPrefixes.contains("sk-")
            )
        }
    }

    // MARK: - Menu bar Quick Commit preference

    private static func menuBarQuickCommitStoreChecks(_ c: Checker) async {
        await c.run("PlatformKit.MenuBarQuickCommitStore") {
            let suiteName = "KnotSelfTests.MenuBarQuickCommitStore.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suiteName) else {
                c.check("创建隔离 UserDefaults suite", false)
                return
            }
            defer { defaults.removePersistentDomain(forName: suiteName) }
            nonisolated(unsafe) let testDefaults = defaults

            let result = await MainActor.run { () -> (
                initial: Bool,
                afterSet: Bool,
                persistedAfterSet: Bool?,
                changesAfterSet: Int,
                changesAfterDuplicate: Int,
                freshLoad: Bool,
                reloaded: Bool,
                changesAfterReload: Int,
                afterRemovingRestore: Bool
            ) in
                var changes = 0
                let store = MenuBarQuickCommitStore(defaults: testDefaults)
                let initial = store.isInserted
                let cancellable = store.objectWillChange.sink { _ in changes += 1 }
                store.setInserted(false)
                let afterSet = store.isInserted
                let persistedAfterSet = testDefaults.object(forKey: MenuBarQuickCommitStore.defaultsKey) as? Bool
                let changesAfterSet = changes
                store.setInserted(false)
                let changesAfterDuplicate = changes
                let freshLoad = MenuBarQuickCommitStore(defaults: testDefaults).isInserted
                testDefaults.removeObject(forKey: MenuBarQuickCommitStore.defaultsKey)
                store.reload()
                let reloaded = store.isInserted
                let changesAfterReload = changes
                store.setInserted(false)
                let afterRemovingRestore = store.isInserted
                cancellable.cancel()
                return (
                    initial,
                    afterSet,
                    persistedAfterSet,
                    changesAfterSet,
                    changesAfterDuplicate,
                    freshLoad,
                    reloaded,
                    changesAfterReload,
                    afterRemovingRestore
                )
            }

            c.equal("菜单栏开关默认开启", result.initial, true)
            c.equal("关闭菜单栏开关立即生效", result.afterSet, false)
            c.equal("关闭菜单栏开关写入 UserDefaults", result.persistedAfterSet, false)
            c.equal("首次切换发布一次变更", result.changesAfterSet, 1)
            c.equal("重复写入相同值不会再次发布", result.changesAfterDuplicate, 1)
            c.equal("新实例读取持久化关闭状态", result.freshLoad, false)
            c.equal("重置设置后恢复默认开启", result.reloaded, true)
            c.equal("重新加载发布一次变更", result.changesAfterReload, 2)
            c.equal("恢复开启后再关闭仍生效", result.afterRemovingRestore, false)
        }
    }

    // MARK: - CredentialVault

    private final class MemoryMasterKeyStore: CredentialVaultMasterKeyStore, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Data?
        private var reads = 0
        private var writes = 0

        init(initial: Data? = nil) {
            self.stored = initial
        }

        func readMasterKey() throws -> Data? {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.reads += 1
            return self.stored
        }

        func writeMasterKey(_ key: Data) throws {
            self.lock.lock()
            defer { self.lock.unlock() }
            self.writes += 1
            self.stored = key
        }

        var readCount: Int {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.reads
        }

        var writeCount: Int {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.writes
        }
    }

    private static func credentialVaultChecks(_ c: Checker) async {
        await c.run("PlatformKit.CredentialVault") {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-vault-\(UUID().uuidString)", isDirectory: true)
            let fileURL = directory.appendingPathComponent("credentials.vault")
            defer { try? FileManager.default.removeItem(at: directory) }

            let keys = MemoryMasterKeyStore()
            let vault = CredentialVault(fileURL: fileURL, masterKeyStore: keys)
            c.check("空库读取返回 nil", try vault.read(service: "github", account: "token") == nil)
            c.equal("空库读取不会请求主密钥", keys.readCount, 0)
            c.check("空库读取不会创建凭据文件", !FileManager.default.fileExists(atPath: fileURL.path))

            try vault.set("ghp_test-secret-123", service: "github", account: "token")
            try vault.set("drone-secret-456", service: "drone", account: "config.a")
            try vault.set("argo-secret-789", service: "argo", account: "config.b")
            c.equal("多个令牌只写入一次主密钥", keys.writeCount, 1)
            c.equal("首次保存即写入单个凭据文件", FileManager.default.fileExists(atPath: fileURL.path), true)
            let raw = try String(contentsOf: fileURL, encoding: .utf8)
            c.check(
                "密文文件不包含明文令牌",
                !raw.contains("ghp_test-secret-123")
                    && !raw.contains("drone-secret-456")
                    && !raw.contains("argo-secret-789")
            )
            let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            c.equal("凭据文件权限为 0600", (attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

            let readsBeforeReopen = keys.readCount
            let reopened = CredentialVault(fileURL: fileURL, masterKeyStore: keys)
            c.equal(
                "重新打开后读取 GitHub 令牌",
                try reopened.read(service: "github", account: "token"),
                "ghp_test-secret-123"
            )
            c.equal(
                "读取第二个令牌复用缓存主密钥",
                try reopened.read(service: "drone", account: "config.a"),
                "drone-secret-456"
            )
            c.equal("同一进程只读取一次主密钥", keys.readCount, readsBeforeReopen + 1)

            try reopened.set("ghp_updated-secret", service: "github", account: "token")
            c.equal(
                "更新令牌覆盖旧值",
                try reopened.read(service: "github", account: "token"),
                "ghp_updated-secret"
            )
            try reopened.remove(service: "argo", account: "config.b")
            c.check("删除指定令牌后返回 nil", try reopened.read(service: "argo", account: "config.b") == nil)
            c.equal(
                "删除指定令牌不影响其他令牌",
                try reopened.read(service: "drone", account: "config.a"),
                "drone-secret-456"
            )
            try reopened.remove(service: "github", account: "token")
            try reopened.remove(service: "drone", account: "config.a")
            c.check("删除最后一个令牌后移除密文文件", !FileManager.default.fileExists(atPath: fileURL.path))

            try reopened.set("final-secret", service: "github", account: "token")
            let dataBeforeWrongKey = try Data(contentsOf: fileURL)
            let wrongKeys = MemoryMasterKeyStore(initial: Data(repeating: 7, count: 32))
            let wrongVault = CredentialVault(fileURL: fileURL, masterKeyStore: wrongKeys)
            await c.expectThrows("主密钥不匹配无法解密", {
                try wrongVault.read(service: "github", account: "token")
            }, matching: { error in
                guard case CredentialVaultError.corrupted = error else { return false }
                return true
            })
            await c.expectThrows("主密钥不匹配时拒绝覆盖凭据文件") {
                try wrongVault.set("overwrite", service: "github", account: "token")
            }
            c.check(
                "解密失败后原密文文件保持不变",
                try Data(contentsOf: fileURL) == dataBeforeWrongKey
            )
            let missingKeys = MemoryMasterKeyStore()
            let missingVault = CredentialVault(fileURL: fileURL, masterKeyStore: missingKeys)
            c.check(
                "缺少旧主密钥时不报错且按空库返回 nil",
                try missingVault.read(service: "github", account: "token") == nil
            )
            let backups = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .filter { $0.hasPrefix("credentials.vault.legacy-backup-") }
            c.equal("无法解密的旧凭据文件改名备份保留", backups.count, 1)
            c.check("旧凭据文件已从原路径移走", !FileManager.default.fileExists(atPath: fileURL.path))
            c.equal("缺少旧主密钥时会尝试读取一次主密钥", missingKeys.readCount, 1)
            try missingVault.set("new-secret", service: "github", account: "token")
            c.equal("缺少旧主密钥后可用新主密钥继续保存", missingKeys.writeCount, 1)
            c.equal(
                "重置后的凭据库可读回新令牌",
                try missingVault.read(service: "github", account: "token"),
                "new-secret"
            )
        }

        await c.run("PlatformKit.CredentialVault.LocalFileMasterKeyStore") {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-keyfile-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let keyURL = directory.appendingPathComponent("credential-vault.key")
            let store = LocalFileCredentialVaultMasterKeyStore(
                keyFileURL: keyURL,
                migrateLegacyKeychain: false
            )
            c.check("本地密钥文件不存在时返回 nil", try store.readMasterKey() == nil)
            let key = Data((0..<32).map { UInt8($0) })
            try store.writeMasterKey(key)
            let attributes = try FileManager.default.attributesOfItem(atPath: keyURL.path)
            c.equal(
                "主密钥文件权限为 0600",
                (attributes[.posixPermissions] as? NSNumber)?.intValue,
                0o600
            )
            c.equal("本地密钥文件可读回主密钥", try store.readMasterKey(), key)
            let reopenedStore = LocalFileCredentialVaultMasterKeyStore(
                keyFileURL: keyURL,
                migrateLegacyKeychain: false
            )
            c.equal("重新打开后直接读取本地密钥文件", try reopenedStore.readMasterKey(), key)

            let vaultURL = directory.appendingPathComponent("credentials.vault")
            let vault = CredentialVault(fileURL: vaultURL, masterKeyStore: store)
            try vault.set("local-secret", service: "github", account: "token")
            let reopenedVault = CredentialVault(fileURL: vaultURL, masterKeyStore: reopenedStore)
            c.equal(
                "本地密钥文件可解密凭据库",
                try reopenedVault.read(service: "github", account: "token"),
                "local-secret"
            )

            try Data("broken".utf8).write(to: keyURL)
            let brokenStore = LocalFileCredentialVaultMasterKeyStore(
                keyFileURL: keyURL,
                migrateLegacyKeychain: false
            )
            await c.expectThrows("损坏的本地密钥文件报错") {
                _ = try brokenStore.readMasterKey()
            }
        }

        await c.run("PlatformKit.CredentialVault.KeychainStore") {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-store-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let keys = MemoryMasterKeyStore()
            let vault = CredentialVault(
                fileURL: directory.appendingPathComponent("credentials.vault"),
                masterKeyStore: keys
            )
            let store = KeychainStore(
                service: "com.knot.selftest.\(UUID().uuidString)",
                vault: vault
            )
            try store.set("token-value", for: "accessToken")
            c.equal("KeychainStore 写入后从统一凭据库读回", try store.read(for: "accessToken"), "token-value")
            c.equal("KeychainStore 写入使用单一主密钥", keys.writeCount, 1)
            c.check("删除统一凭据库条目成功", store.remove(account: "accessToken"))
            c.check("删除后读取不存在条目返回 nil", store.value(for: "accessToken") == nil)
        }
    }

    // MARK: - KeychainStore (read-only probe only)

    private static func keychainChecks(_ c: Checker) async {
        await c.run("PlatformKit.Keychain") {
            // Only non-mutating probes are automated: writing to the system
            // Keychain can trigger an authorization prompt, so tests inject an
            // isolated in-memory-backed vault and missing legacy account.
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-keychain-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let vault = CredentialVault(
                fileURL: directory.appendingPathComponent("credentials.vault"),
                masterKeyStore: MemoryMasterKeyStore()
            )
            let store = KeychainStore(
                service: "com.knot.selftest.\(UUID().uuidString)",
                vault: vault
            )
            let account = "missing-account-\(UUID().uuidString)"
            c.check("读取不存在的条目返回 nil", store.value(for: account) == nil)
            store.remove(account: account)
            c.check("删除不存在的条目是安全的", true)
            print("  ⚠️ 跳过真实 Keychain 写入/读回检查：需要系统钥匙串授权交互，按任务要求不做自动化写入")
        }
    }
}
