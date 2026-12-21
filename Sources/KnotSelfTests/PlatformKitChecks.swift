import Combine
import Foundation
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
        await menuBarQuickCommitStoreChecks(c)
        await keychainChecks(c)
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

    // MARK: - KeychainStore (read-only probe only)

    private static func keychainChecks(_ c: Checker) async {
        await c.run("PlatformKit.Keychain") {
            // Only non-mutating probes are automated: writing to the Keychain
            // can trigger a system authorization prompt, which self tests must
            // never do.
            let store = KeychainStore(service: "com.knot.selftest.\(UUID().uuidString)")
            let account = "missing-account-\(UUID().uuidString)"
            c.check("读取不存在的条目返回 nil", store.value(for: account) == nil)
            store.remove(account: account)
            c.check("删除不存在的条目是安全的", true)
            print("  ⚠️ 跳过 Keychain 写入/读回检查：需要系统钥匙串授权交互，按任务要求不做自动化写入")
        }
    }
}
