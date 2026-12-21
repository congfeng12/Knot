import Foundation
import PlatformKit

/// Self checks for fail-closed update signature verification built on the
/// Security framework. Real Developer ID signed packages require external
/// credentials; these checks cover Team ID resolution, requirement text and
/// unsigned/ad-hoc bundle rejection.
public enum UpdateValidationChecks {
    public static func run(_ c: Checker) async {
        let passedBefore = c.passed
        await checkTeamResolution(c)
        await checkRequirement(c)
        await checkUnsignedAndAdHocRejection(c)
        await checkOptionalRealSignedPackage(c)
        let failed = c.failures.filter { $0.group.hasPrefix("UpdateValidation") }.count
        print("  UpdateValidationChecks: \(c.passed - passedBefore) 项通过，\(failed) 项失败")
    }
}

private extension UpdateValidationChecks {
    static func checkTeamResolution(_ c: Checker) async {
        await c.run("UpdateValidation team resolution") {
            c.equal(
                "有效注入 Team ID 且无当前签名时通过",
                try UpdateSignatureValidator.resolveExpectedTeamIdentifier(
                    injected: "ABCDE12345",
                    current: nil
                ),
                "ABCDE12345"
            )
            c.equal(
                "当前应用 Team ID 与注入一致时通过",
                try UpdateSignatureValidator.resolveExpectedTeamIdentifier(
                    injected: "ABCDE12345",
                    current: "ABCDE12345"
                ),
                "ABCDE12345"
            )
            c.equal(
                "前后空白被去除",
                try UpdateSignatureValidator.resolveExpectedTeamIdentifier(
                    injected: "  ABCDE12345\n",
                    current: nil
                ),
                "ABCDE12345"
            )
            await c.expectThrows(
                "缺少注入 Team ID 时 fail-closed",
                { try UpdateSignatureValidator.resolveExpectedTeamIdentifier(injected: nil, current: nil) },
                matching: { $0 as? UpdateSignatureValidationError == .missingTeamIdentifier }
            )
            await c.expectThrows(
                "空注入 Team ID 时 fail-closed",
                { try UpdateSignatureValidator.resolveExpectedTeamIdentifier(injected: "   ", current: nil) },
                matching: { $0 as? UpdateSignatureValidationError == .missingTeamIdentifier }
            )
            await c.expectThrows(
                "格式错误的 Team ID 被拒绝",
                { try UpdateSignatureValidator.resolveExpectedTeamIdentifier(injected: "abcde12345", current: nil) },
                matching: { $0 as? UpdateSignatureValidationError == .invalidTeamIdentifier("abcde12345") }
            )
            await c.expectThrows(
                "当前应用 Team ID 与注入不一致时 fail-closed",
                {
                    try UpdateSignatureValidator.resolveExpectedTeamIdentifier(
                        injected: "ABCDE12345",
                        current: "ZZZZZ99999"
                    )
                },
                matching: {
                    $0 as? UpdateSignatureValidationError == .currentTeamMismatch(
                        current: "ZZZZZ99999",
                        expected: "ABCDE12345"
                    )
                }
            )
            let current = UpdateSignatureValidator.currentAppTeamIdentifier()
            if let current {
                c.check("运行中应用 Team ID 合法", UpdateSignatureValidator.isValidTeamIdentifier(current))
            } else {
                c.check("未签名测试进程不伪造 Team ID", true)
            }
        }
    }

    static func checkRequirement(_ c: Checker) async {
        await c.run("UpdateValidation requirement") {
            let requirement = UpdateSignatureValidator.requirementString(
                bundleID: "com.knot.gitclient",
                teamID: "ABCDE12345"
            )
            c.check("requirement 包含 identifier", requirement.contains(#"identifier "com.knot.gitclient""#))
            c.check("requirement 锚定 Apple 签发链", requirement.contains("anchor apple generic"))
            c.check("requirement 校验证书 OU", requirement.contains(#"certificate leaf[subject.OU] = "ABCDE12345""#))
            c.check("10 位大写字母数字 Team ID 合法", UpdateSignatureValidator.isValidTeamIdentifier("ABCDE12345"))
            c.check("短 Team ID 非法", !UpdateSignatureValidator.isValidTeamIdentifier("ABCDE1234"))
            c.check("小写 Team ID 非法", !UpdateSignatureValidator.isValidTeamIdentifier("abcde12345"))
            c.check("含符号 Team ID 非法", !UpdateSignatureValidator.isValidTeamIdentifier("ABCDE-2345"))
        }
    }

    static func checkUnsignedAndAdHocRejection(_ c: Checker) async {
        await c.run("UpdateValidation unsigned rejection") {
            let fixture = try makeTestApp(signed: false)
            defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }
            await c.expectThrows(
                "未签名候选应用被拒绝",
                {
                    try UpdateSignatureValidator.validateApp(
                        at: fixture,
                        expectedTeamID: "ABCDE12345",
                        expectedBundleID: "com.knot.gitclient"
                    )
                },
                matching: { error in
                    guard let error = error as? UpdateSignatureValidationError else { return false }
                    switch error {
                    case .staticCodeCheckFailed, .staticCodeCreateFailed, .signingInfoUnavailable:
                        return true
                    default:
                        return false
                    }
                }
            )
        }

        await c.run("UpdateValidation ad-hoc rejection") {
            let fixture = try makeTestApp(signed: true)
            defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }
            await c.expectThrows(
                "ad-hoc 签名候选应用被拒绝",
                {
                    try UpdateSignatureValidator.validateApp(
                        at: fixture,
                        expectedTeamID: "ABCDE12345",
                        expectedBundleID: "com.knot.gitclient"
                    )
                },
                matching: { error in
                    guard let error = error as? UpdateSignatureValidationError else { return false }
                    switch error {
                    case .staticCodeCheckFailed, .staticCodeCreateFailed, .signingInfoUnavailable:
                        return true
                    default:
                        return false
                    }
                }
            )
            // Tamper with the signed bundle; it must still be rejected.
            try? "tampered".write(
                to: fixture.appendingPathComponent("Contents/Resources/extra.txt"),
                atomically: true,
                encoding: .utf8
            )
            await c.expectThrows(
                "篡改后的候选应用被拒绝",
                {
                    try UpdateSignatureValidator.validateApp(
                        at: fixture,
                        expectedTeamID: "ABCDE12345",
                        expectedBundleID: "com.knot.gitclient"
                    )
                },
                matching: { $0 is UpdateSignatureValidationError }
            )
        }
    }

    /// Optional post-credential verification hook: set
    /// `KNOT_VERIFY_SIGNED_UPDATE_APP` and `APPLE_TEAM_ID` to validate a real
    /// Developer ID signed/notarized candidate bundle with the same Security
    /// framework path used by the in-app updater.
    static func checkOptionalRealSignedPackage(_ c: Checker) async {
        let environment = ProcessInfo.processInfo.environment
        guard let appPath = environment["KNOT_VERIFY_SIGNED_UPDATE_APP"],
              !appPath.isEmpty else { return }
        await c.run("UpdateValidation real signed package") {
            let teamID = environment["APPLE_TEAM_ID"] ?? ""
            let bundleID = environment["KNOT_VERIFY_SIGNED_UPDATE_BUNDLE_ID"] ?? "com.knot.gitclient"
            c.check("真实签名验证 Team ID 格式有效", UpdateSignatureValidator.isValidTeamIdentifier(teamID))
            guard UpdateSignatureValidator.isValidTeamIdentifier(teamID) else { return }
            do {
                try UpdateSignatureValidator.validateApp(
                    at: URL(fileURLWithPath: appPath),
                    expectedTeamID: teamID,
                    expectedBundleID: bundleID
                )
                c.check("真实 Developer ID 签名包通过 Security 校验", true)
            } catch {
                c.check("真实 Developer ID 签名包通过 Security 校验: \(error)", false)
            }
        }
    }

    /// Creates a minimal `.app` bundle for unsigned/ad-hoc rejection tests.
    static func makeTestApp(signed: Bool) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-fixture-\(UUID().uuidString)", isDirectory: true)
        let app = root.appendingPathComponent("Knot.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let macos = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.knot.gitclient",
            "CFBundleExecutable": "Knot",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "21",
            "CFBundlePackageType": "APPL",
            "CFBundleName": "Knot",
        ]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try plistData.write(to: contents.appendingPathComponent("Info.plist"))
        // Copy the current test executable as the bundle executable so codesign
        // can prepare a valid ad-hoc signature around a real Mach-O binary.
        let executable = macos.appendingPathComponent("Knot")
        let selfPath = Bundle.main.executableURL
            ?? URL(fileURLWithPath: CommandLine.arguments[0])
        try FileManager.default.copyItem(at: selfPath, to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        if signed {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            process.arguments = ["--force", "--sign", "-", app.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw UpdateSignatureValidationError.staticCodeCreateFailed(process.terminationStatus)
            }
        }
        return app
    }
}
