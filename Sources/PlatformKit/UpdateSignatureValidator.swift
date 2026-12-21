import Foundation
import Security

/// Fail-closed update signature verification failures.
///
/// `UpdateInstaller` maps these values to localized user-facing text. The
/// Developer ID validator never fabricates a Team ID or falls back to an
/// unsigned/ad-hoc bundle; the explicit prerelease mode below only accepts a
/// structurally valid, signed beta/RC candidate with the matching bundle id.
public enum UpdateSignatureValidationError: Error, Equatable, Sendable {
    case missingTeamIdentifier
    case invalidTeamIdentifier(String)
    case currentTeamMismatch(current: String, expected: String)
    case requirementCreateFailed(Int32)
    case staticCodeCreateFailed(Int32)
    case staticCodeCheckFailed(Int32)
    case signingInfoUnavailable(Int32)
    case identifierMismatch(expected: String, actual: String?)
    case missingSignatureTeamIdentifier
    case teamMismatch(expected: String, actual: String)
}

/// 当前运行的构建应采用的更新包校验策略。
public enum UpdateVerificationMode: Equatable, Sendable {
    /// Developer ID 签名构建：候选包必须满足注入 Team ID 对应的 Apple 签发链要求。
    case developerID(teamID: String)
    /// ad-hoc 签名的预发布构建：没有 Team ID，只校验候选包代码签名结构与 bundle id。
    case adHocPrerelease
}

/// Security-framework based static code validation for downloaded updates.
public enum UpdateSignatureValidator {
    /// Resolves the expected Team ID from trusted build metadata and checks it
    /// against the currently running signed application.
    ///
    /// - Parameters:
    ///   - injected: Value of `KnotTeamIdentifier` injected from `APPLE_TEAM_ID` at build time.
    ///   - current: Team ID reported by the running app's own signature, if signed.
    /// - Returns: Validated 10-character Team ID.
    public static func resolveExpectedTeamIdentifier(
        injected: String?,
        current: String?
    ) throws -> String {
        let expected = injected?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !expected.isEmpty else {
            throw UpdateSignatureValidationError.missingTeamIdentifier
        }
        guard isValidTeamIdentifier(expected) else {
            throw UpdateSignatureValidationError.invalidTeamIdentifier(expected)
        }
        let running = current?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !running.isEmpty, running != expected {
            throw UpdateSignatureValidationError.currentTeamMismatch(
                current: running,
                expected: expected
            )
        }
        return expected
    }

    /// 解析当前构建应使用的更新包校验策略。
    ///
    /// - 注入了 Team ID 的构建（正式版或已签名预发布版）继续执行 Developer ID 锚定校验。
    /// - 仅在预发布版本、且当前运行应用与构建元数据都没有 Team ID 的 ad-hoc 构建上，
    ///   才切换到 `adHocPrerelease`；正式版本缺失 Team ID 仍保持 fail-closed。
    ///
    /// - Parameters:
    ///   - injected: 构建时注入的 `KnotTeamIdentifier`，缺失时为 `nil`。
    ///   - current: 当前运行应用签名中的 Team ID，ad-hoc/未签名时为 `nil`。
    ///   - currentVersion: 当前应用版本号（来自 Info.plist 的 `CFBundleShortVersionString`）。
    /// - Returns: 解析后的校验策略。
    public static func resolveVerificationMode(
        injected: String?,
        current: String?,
        currentVersion: String?
    ) throws -> UpdateVerificationMode {
        if let injected {
            let expected = injected.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !expected.isEmpty else {
                throw UpdateSignatureValidationError.missingTeamIdentifier
            }
            return .developerID(
                teamID: try resolveExpectedTeamIdentifier(injected: expected, current: current)
            )
        }
        let running = current?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard running.isEmpty, isPrereleaseVersion(currentVersion) else {
            throw UpdateSignatureValidationError.missingTeamIdentifier
        }
        return .adHocPrerelease
    }

    /// 判断版本号是否为预发布版本（如 `0.7.2-beta`、`1.0.0-rc.1`）。
    public static func isPrereleaseVersion(_ value: String?) -> Bool {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return false
        }
        var normalized = raw
        if normalized.lowercased().hasPrefix("v") {
            normalized.removeFirst()
        }
        let withoutBuild = normalized
            .split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? normalized
        let pieces = withoutBuild.split(
            separator: "-",
            maxSplits: 1,
            omittingEmptySubsequences: false
        )
        guard pieces.count == 2 else { return false }
        return !String(pieces[1]).split(separator: ".").isEmpty
    }

    /// Team ID of the currently running executable, if it is Apple-signed with
    /// a Team Identifier. Unsigned/ad-hoc executables return nil.
    public static func currentAppTeamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess,
              let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess,
              let staticCode else { return nil }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &info) == errSecSuccess,
              let dictionary = info as? [String: Any] else { return nil }
        guard let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String else {
            return nil
        }
        let trimmed = team.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Requirement string anchored to Apple's Developer ID chain and the
    /// expected Team ID in the leaf certificate's OU.
    public static func requirementString(bundleID: String, teamID: String) -> String {
        let escapedBundle = escapeRequirementString(bundleID)
        let escapedTeam = escapeRequirementString(teamID)
        return """
        identifier "\(escapedBundle)"
        and anchor apple generic
        and certificate leaf[subject.OU] = "\(escapedTeam)"
        """
    }

    /// Validates the candidate app bundle with Security framework APIs:
    /// static code validity for all architectures with the Developer ID
    /// requirement, then identifier/Team Identifier cross-checks.
    public static func validateApp(
        at appURL: URL,
        expectedTeamID: String,
        expectedBundleID: String
    ) throws {
        guard isValidTeamIdentifier(expectedTeamID) else {
            throw UpdateSignatureValidationError.invalidTeamIdentifier(expectedTeamID)
        }
        guard !expectedBundleID.isEmpty else {
            throw UpdateSignatureValidationError.identifierMismatch(
                expected: expectedBundleID,
                actual: nil
            )
        }

        let requirementText = requirementString(bundleID: expectedBundleID, teamID: expectedTeamID)
        let info = try validateStaticCode(at: appURL, requirementText: requirementText)
        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        guard identifier == expectedBundleID else {
            throw UpdateSignatureValidationError.identifierMismatch(
                expected: expectedBundleID,
                actual: identifier
            )
        }
        guard let team = info[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty else {
            throw UpdateSignatureValidationError.missingSignatureTeamIdentifier
        }
        guard team == expectedTeamID else {
            throw UpdateSignatureValidationError.teamMismatch(
                expected: expectedTeamID,
                actual: team
            )
        }
    }

    /// 校验 ad-hoc 预发布通道的更新候选包。
    ///
    /// 该模式只用于没有 Team ID 的 Beta/RC 构建：要求候选包存在有效代码签名
    /// （校验全部架构、严格校验与嵌套代码）且 `CFBundleIdentifier` 与当前应用一致。
    /// 正式版本不会进入该模式，仍必须通过 Developer ID 与注入 Team ID 的校验。
    public static func validateAdHocPrereleaseApp(
        at appURL: URL,
        expectedBundleID: String
    ) throws {
        guard !expectedBundleID.isEmpty else {
            throw UpdateSignatureValidationError.identifierMismatch(
                expected: expectedBundleID,
                actual: nil
            )
        }
        let requirementText = "identifier \"\(escapeRequirementString(expectedBundleID))\""
        let info = try validateStaticCode(at: appURL, requirementText: requirementText)
        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        guard identifier == expectedBundleID else {
            throw UpdateSignatureValidationError.identifierMismatch(
                expected: expectedBundleID,
                actual: identifier
            )
        }
    }

    /// 创建并校验静态代码签名要求，返回签名信息供调用方继续核对标识与 Team ID。
    private static func validateStaticCode(
        at appURL: URL,
        requirementText: String
    ) throws -> [String: Any] {
        var requirement: SecRequirement?
        let requirementStatus = SecRequirementCreateWithString(
            requirementText as CFString,
            SecCSFlags(),
            &requirement
        )
        guard requirementStatus == errSecSuccess, let requirement else {
            throw UpdateSignatureValidationError.requirementCreateFailed(requirementStatus)
        }

        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(
            appURL as CFURL,
            SecCSFlags(),
            &staticCode
        )
        guard createStatus == errSecSuccess, let staticCode else {
            throw UpdateSignatureValidationError.staticCodeCreateFailed(createStatus)
        }

        let validationFlags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures
                | kSecCSStrictValidate
                | kSecCSCheckNestedCode
        )
        let checkStatus = SecStaticCodeCheckValidity(staticCode, validationFlags, requirement)
        guard checkStatus == errSecSuccess else {
            throw UpdateSignatureValidationError.staticCodeCheckFailed(checkStatus)
        }

        var rawInfo: CFDictionary?
        let infoStatus = SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &rawInfo
        )
        guard infoStatus == errSecSuccess,
              let info = rawInfo as? [String: Any] else {
            throw UpdateSignatureValidationError.signingInfoUnavailable(infoStatus)
        }
        return info
    }

    public static func isValidTeamIdentifier(_ value: String) -> Bool {
        guard value.count == 10 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
        }
    }

    private static func escapeRequirementString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
