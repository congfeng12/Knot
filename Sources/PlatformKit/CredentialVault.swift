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
            return "无法读取统一凭据库的主密钥，请检查 macOS 钥匙串访问权限。"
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

/// 统一凭据库主密钥的存储后端。生产环境只保存一个主密钥条目，测试可注入内存实现。
public protocol CredentialVaultMasterKeyStore: Sendable {
    func readMasterKey() throws -> Data?
    func writeMasterKey(_ key: Data) throws
}

/// 将统一凭据库的唯一主密钥保存到 macOS 钥匙串。
///
/// 所有项目、所有服务的令牌都在同一个 AES-GCM 加密文件中，解密只需要读取
/// 这一条主密钥。应用签名变化后系统最多为这一个条目请求一次钥匙串授权，
/// 不再按项目或令牌数量逐项弹窗。
public struct SystemCredentialVaultMasterKeyStore: CredentialVaultMasterKeyStore {
    public static let keychainService = "com.knot.gitclient.credential-vault"
    public static let keychainAccount = "masterKey"

    private let keychain: SystemKeychainStore
    private let account: String

    public init(
        service: String = Self.keychainService,
        account: String = Self.keychainAccount
    ) {
        self.keychain = SystemKeychainStore(service: service)
        self.account = account
    }

    public func readMasterKey() throws -> Data? {
        guard let encoded = try keychain.read(for: account)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !encoded.isEmpty else {
            return nil
        }
        guard let data = Data(base64Encoded: encoded), data.count == 32 else {
            throw CredentialVaultError.invalidMasterKey
        }
        return data
    }

    public func writeMasterKey(_ key: Data) throws {
        try keychain.set(key.base64EncodedString(), for: account)
    }
}

/// 应用内所有令牌共享的加密凭据库。
///
/// 令牌以服务名和账户名为索引，整体加密后原子写入
/// `~/Library/Application Support/Knot/credentials.vault`。文件使用 AES-GCM
/// 认证加密（`kSecAttrAccessibleWhenUnlockedThisDeviceOnly` 主密钥位于钥匙串），
/// 目录权限 0700、文件权限 0600。首个令牌创建时就初始化主密钥；进程内缓存
/// 解密结果，因此无论有多少项目或令牌，一次授权即可在整个进程生命周期复用。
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
        masterKeyStore: SystemCredentialVaultMasterKeyStore()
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
        masterKeyStore: any CredentialVaultMasterKeyStore = SystemCredentialVaultMasterKeyStore()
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
            // 取消一次授权后，后续读取复用该错误，避免在循环/多任务中反复弹窗。
            self.cachedReadFailure = error
            throw error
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
            throw CredentialVaultError.missingMasterKey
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
