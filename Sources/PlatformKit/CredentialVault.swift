import CryptoKit
import Foundation
import Security

/// 统一凭据库错误。错误文案只包含通用原因，不包含任何令牌内容或文件密文。
public enum CredentialVaultError: Error, LocalizedError, Sendable {
    case missingMasterKey
    case invalidMasterKey
    case corrupted(String)
    case readFailed(String)
    case writeFailed(String)
    case randomGenerationFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .missingMasterKey:
            return "无法读取统一凭据库的主密钥文件。"
        case .invalidMasterKey:
            return "统一凭据库的主密钥无效。"
        case .corrupted(let detail):
            return "统一凭据库无法解密：\(detail)"
        case .readFailed(let detail):
            return "读取统一凭据库失败：\(detail)"
        case .writeFailed(let detail):
            return "写入统一凭据库失败：\(detail)"
        case .randomGenerationFailed(let status):
            return "生成统一凭据库主密钥失败（\(status)）。"
        }
    }
}

/// 统一凭据库主密钥的存储后端。生产环境只保存一个主密钥文件，测试可注入内存实现。
public protocol CredentialVaultMasterKeyStore: Sendable {
    func readMasterKey() throws -> Data?
    func writeMasterKey(_ key: Data) throws
}

/// 将统一凭据库的唯一主密钥保存在本地应用支持目录的密钥文件中。
///
/// 密钥文件只允许当前用户读写（目录 0700、文件 0600），读取时不再经过
/// macOS 钥匙串，因此应用更新或签名变化后不会弹出系统密码授权框。
/// 旧版本曾把主密钥保存在钥匙串中，这里仅在其尚未迁移时做一次静默读取：
/// 读取过程禁止任何用户交互，无法无感读取时直接按“没有旧密钥”处理。
public struct LocalFileCredentialVaultMasterKeyStore: CredentialVaultMasterKeyStore {
    public static let legacyKeychainService = "com.knot.gitclient.credential-vault"
    public static let legacyKeychainAccount = "masterKey"
    public static let keyFileName = "credential-vault.key"

    public let keyFileURL: URL
    private let legacyKeychain: SystemKeychainStore?

    public init(
        keyFileURL: URL = CredentialVault.defaultFileURL
            .deletingLastPathComponent()
            .appendingPathComponent(Self.keyFileName, isDirectory: false),
        migrateLegacyKeychain: Bool = true
    ) {
        self.keyFileURL = keyFileURL
        self.legacyKeychain = migrateLegacyKeychain
            ? SystemKeychainStore(service: Self.legacyKeychainService)
            : nil
    }

    public func readMasterKey() throws -> Data? {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: keyFileURL.path) {
            let raw: String
            do {
                raw = try String(contentsOf: keyFileURL, encoding: .utf8)
            } catch {
                throw CredentialVaultError.readFailed(error.localizedDescription)
            }
            let encoded = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = Data(base64Encoded: encoded), data.count == 32 else {
                throw CredentialVaultError.invalidMasterKey
            }
            return data
        }
        guard let legacy = legacyKeychain?
            .readSilently(for: Self.legacyKeychainAccount)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !legacy.isEmpty,
            let data = Data(base64Encoded: legacy),
            data.count == 32 else {
            return nil
        }
        try writeMasterKey(data)
        _ = legacyKeychain?.removeSilently(account: Self.legacyKeychainAccount)
        return data
    }

    public func writeMasterKey(_ key: Data) throws {
        guard key.count == 32 else {
            throw CredentialVaultError.invalidMasterKey
        }
        guard let encodedData = key.base64EncodedString().data(using: .utf8) else {
            throw CredentialVaultError.writeFailed("无法编码主密钥")
        }
        let directory = keyFileURL.deletingLastPathComponent()
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? fileManager.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path
            )
            try encodedData.write(to: keyFileURL, options: .atomic)
            try? fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: keyFileURL.path
            )
        } catch {
            throw CredentialVaultError.writeFailed(error.localizedDescription)
        }
    }
}

/// 应用内所有令牌共享的加密凭据库。
///
/// 令牌以服务名和账户名为索引，整体加密后原子写入
/// `~/Library/Application Support/Knot/credentials.vault`。文件使用 AES-GCM
/// 认证加密，主密钥保存在同目录的本地密钥文件中（目录权限 0700、凭据文件与
/// 主密钥文件权限 0600），读取全程不经过系统钥匙串，不会弹出密码授权框。
/// 进程内缓存解密结果，因此无论有多少项目或令牌，只需读取一次主密钥文件。
public final class CredentialVault: @unchecked Sendable {
    public static let defaultFileURL: URL = {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Knot", isDirectory: true)
            .appendingPathComponent("credentials.vault", isDirectory: false)
    }()

    public static let shared = CredentialVault(
        fileURL: defaultFileURL,
        masterKeyStore: LocalFileCredentialVaultMasterKeyStore()
    )

    private struct Payload: Codable {
        var version: Int = 1
        var services: [String: [String: String]] = [:]
    }

    private struct Envelope: Codable {
        let version: Int
        let sealedBox: Data
    }

    private static let envelopeVersion = 1
    private static let payloadVersion = 1
    private static let associatedData = Data("KnotCredentialVault.v1".utf8)

    public let fileURL: URL
    private let masterKeyStore: any CredentialVaultMasterKeyStore
    private let lock = NSLock()
    private var loaded = false
    private var cachedReadFailure: Error?
    private var masterKeyData: Data?
    private var payload = Payload()

    public init(
        fileURL: URL = CredentialVault.defaultFileURL,
        masterKeyStore: any CredentialVaultMasterKeyStore = LocalFileCredentialVaultMasterKeyStore()
    ) {
        self.fileURL = fileURL
        self.masterKeyStore = masterKeyStore
    }

    /// 读取指定服务与账户的令牌；不存在时返回 nil。
    public func read(service: String, account: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        try self.prepareForReadLocked()
        return self.payload.services[service]?[account]
    }

    /// 保存令牌。只更新内存中的副本，待加密文件原子写入成功后才生效。
    public func set(_ value: String, service: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try self.prepareForWriteLocked()
        var candidate = self.payload
        candidate.version = Self.payloadVersion
        candidate.services[service, default: [:]][account] = value
        guard !candidate.services.isEmpty else { return }
        try self.persistLocked(candidate)
        self.payload = candidate
    }

    /// 删除令牌；删除最后一个令牌后会移除密文文件，后续启动无需读取主密钥。
    public func remove(service: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }

        if !self.loaded, !FileManager.default.fileExists(atPath: self.fileURL.path) {
            return
        }
        try self.prepareForWriteLocked()
        guard var serviceSecrets = self.payload.services[service],
              serviceSecrets.removeValue(forKey: account) != nil else {
            return
        }
        var candidate = self.payload
        if serviceSecrets.isEmpty {
            candidate.services.removeValue(forKey: service)
        } else {
            candidate.services[service] = serviceSecrets
        }
        if candidate.services.isEmpty {
            try self.removeFileLocked()
            self.payload = candidate
            return
        }
        try self.persistLocked(candidate)
        self.payload = candidate
    }

    // MARK: - Loading and persistence

    private func prepareForReadLocked() throws {
        if self.loaded { return }
        if let failure = self.cachedReadFailure { throw failure }
        do {
            try self.loadLocked()
        } catch {
            // 读取失败后复用该错误，避免在循环/多任务中反复尝试。
            self.cachedReadFailure = error
            throw error
        }
    }

    /// 无法获取旧主密钥时，把旧密文文件改名保留（绝不删除），避免后续写入覆盖。
    private func quarantineUnreadableVaultLocked() throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: self.fileURL.path) else { return }
        let backupName = "credentials.vault.legacy-backup-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))"
        let backupURL = self.fileURL
            .deletingLastPathComponent()
            .appendingPathComponent(backupName, isDirectory: false)
        do {
            try fileManager.moveItem(at: self.fileURL, to: backupURL)
            try? fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: backupURL.path
            )
        } catch {
            throw CredentialVaultError.readFailed("无法备份旧凭据库文件：\(error.localizedDescription)")
        }
    }

    private func prepareForWriteLocked() throws {
        if self.loaded { return }
        self.cachedReadFailure = nil
        do {
            try self.loadLocked()
        } catch {
            self.cachedReadFailure = error
            throw error
        }
    }

    private func loadLocked() throws {
        guard FileManager.default.fileExists(atPath: self.fileURL.path) else {
            self.payload = Payload()
            self.loaded = true
            return
        }
        guard let keyData = try self.masterKeyStore.readMasterKey() else {
            // 旧版凭据文件可能由已无法无感读取的旧主密钥加密。这里不弹任何密码框，
            // 只把无法解密的旧文件改名备份，然后以空凭据库继续运行。
            try quarantineUnreadableVaultLocked()
            self.payload = Payload()
            self.loaded = true
            return
        }
        guard keyData.count == 32 else {
            throw CredentialVaultError.invalidMasterKey
        }
        let fileData: Data
        do {
            fileData = try Data(contentsOf: self.fileURL)
        } catch {
            throw CredentialVaultError.readFailed(error.localizedDescription)
        }
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: fileData)
        } catch {
            throw CredentialVaultError.corrupted("文件格式无效")
        }
        guard envelope.version == Self.envelopeVersion else {
            throw CredentialVaultError.corrupted("不支持的凭据库版本")
        }
        guard let sealedBox = try? AES.GCM.SealedBox(combined: envelope.sealedBox) else {
            throw CredentialVaultError.corrupted("密文格式无效")
        }
        let plaintext: Data
        do {
            plaintext = try AES.GCM.open(
                sealedBox,
                using: SymmetricKey(data: keyData),
                authenticating: Self.associatedData
            )
        } catch {
            throw CredentialVaultError.corrupted("主密钥与凭据文件不匹配")
        }
        let decoded: Payload
        do {
            decoded = try JSONDecoder().decode(Payload.self, from: plaintext)
        } catch {
            throw CredentialVaultError.corrupted("凭据内容格式无效")
        }
        guard decoded.version == Self.payloadVersion else {
            throw CredentialVaultError.corrupted("不支持的凭据内容版本")
        }
        self.masterKeyData = keyData
        self.payload = decoded
        self.loaded = true
    }

    private func ensureMasterKeyLocked() throws -> SymmetricKey {
        if let masterKeyData {
            return SymmetricKey(data: masterKeyData)
        }
        let generated = try Self.generateMasterKey()
        try self.masterKeyStore.writeMasterKey(generated)
        self.masterKeyData = generated
        return SymmetricKey(data: generated)
    }

    private func persistLocked(_ candidate: Payload) throws {
        let key = try self.ensureMasterKeyLocked()
        let plaintext: Data
        do {
            plaintext = try JSONEncoder().encode(candidate)
        } catch {
            throw CredentialVaultError.writeFailed(error.localizedDescription)
        }
        let combined: Data
        do {
            guard let sealed = try AES.GCM.seal(
                plaintext,
                using: key,
                authenticating: Self.associatedData
            ).combined else {
                throw CredentialVaultError.writeFailed("无法生成密文")
            }
            combined = sealed
        } catch let error as CredentialVaultError {
            throw error
        } catch {
            throw CredentialVaultError.writeFailed(error.localizedDescription)
        }
        let envelope = Envelope(version: Self.envelopeVersion, sealedBox: combined)
        let data: Data
        do {
            data = try JSONEncoder().encode(envelope)
        } catch {
            throw CredentialVaultError.writeFailed(error.localizedDescription)
        }
        let directory = self.fileURL.deletingLastPathComponent()
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? fileManager.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path
            )
            try data.write(to: self.fileURL, options: .atomic)
            try? fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: self.fileURL.path
            )
        } catch {
            throw CredentialVaultError.writeFailed(error.localizedDescription)
        }
    }

    private func removeFileLocked() throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: self.fileURL.path) else { return }
        do {
            try fileManager.removeItem(at: self.fileURL)
        } catch {
            throw CredentialVaultError.writeFailed(error.localizedDescription)
        }
    }

    private static func generateMasterKey() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw CredentialVaultError.randomGenerationFailed(status)
        }
        return Data(bytes)
    }
}
