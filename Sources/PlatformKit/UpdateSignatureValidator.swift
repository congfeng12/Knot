import Foundation
import Security

/// Fail-closed update signature verification failures.
///
/// `UpdateInstaller` maps these values to localized user-facing text. The
/// validator intentionally never fabricates a Team ID or falls back to an
/// unsigned/ad-hoc bundle.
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
