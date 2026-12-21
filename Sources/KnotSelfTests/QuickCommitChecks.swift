import Foundation
import GitKit
import RepoKit

/// Self checks for menubar Quick Commit result semantics and the shared
/// conflict-marker precheck surfaces.
public enum QuickCommitChecks {
    public static func run(_ c: Checker) async {
        let passedBefore = c.passed
        await checkOutcome(c)
        await checkStageOutcomes(c)
        await checkConflictMarkerPrecheck(c)
        let failed = c.failures.filter { $0.group.hasPrefix("QuickCommit") }.count
        print("  QuickCommitChecks: \(c.passed - passedBefore) 项通过，\(failed) 项失败")
    }
}

private extension QuickCommitChecks {
    static func checkOutcome(_ c: Checker) async {
        await c.run("QuickCommit outcome") {
            let commitFailure = QuickCommitOutcome.commitFailure("commit failed")
            c.equal("提交失败 committed=false", commitFailure.committed, false)
            c.equal("提交失败无 OID", commitFailure.commitOID, nil)
            c.equal("提交失败未尝试推送", commitFailure.pushAttempted, false)
            c.equal("提交失败 pushed=nil", commitFailure.pushed, nil)
            c.equal("提交失败保留错误", commitFailure.errorMessage, "commit failed")

            let commitOnly = QuickCommitOutcome.committed(
                oid: "abc123",
                pushAttempted: false,
                pushed: nil,
                errorMessage: nil
            )
            c.equal("仅提交 committed=true", commitOnly.committed, true)
            c.equal("仅提交保留 OID", commitOnly.commitOID, "abc123")
            c.equal("仅提交未尝试推送", commitOnly.pushAttempted, false)
            c.equal("仅提交 pushed=nil", commitOnly.pushed, nil)
            c.equal("仅提交无错误", commitOnly.errorMessage, nil)

            let pushed = QuickCommitOutcome.committed(
                oid: "abc123",
                pushAttempted: true,
                pushed: true,
                errorMessage: nil
            )
            c.equal("提交并推送 pushed=true", pushed.pushed, true)
            c.equal("提交并推送 attempted=true", pushed.pushAttempted, true)

            let pushFailed = QuickCommitOutcome.committed(
                oid: "abc123",
                pushAttempted: true,
                pushed: false,
                errorMessage: "network down"
            )
            c.equal("推送失败仍视为已提交", pushFailed.committed, true)
            c.equal("推送失败 attempted=true", pushFailed.pushAttempted, true)
            c.equal("推送失败 pushed=false", pushFailed.pushed, false)
            c.equal("推送失败保留错误", pushFailed.errorMessage, "network down")
            c.check("推送失败与提交失败可区分", pushFailed.committed != commitFailure.committed)
            c.check("推送失败与仅提交可区分", pushFailed.pushAttempted != commitOnly.pushAttempted)
            c.check("推送失败与推送成功可区分", pushFailed.pushed != pushed.pushed)
        }
    }

    static func checkStageOutcomes(_ c: Checker) async {
        await c.run("QuickCommit stage outcome") {
            c.equal("staged 完成", QuickStageOutcome.completed, QuickStageOutcome.completed)
            c.check("needsMainWindow 与完成不同", QuickStageOutcome.needsMainWindow("x") != QuickStageOutcome.completed)
            c.check("failed 与 needsMainWindow 不同", QuickStageOutcome.failed("x") != QuickStageOutcome.needsMainWindow("x"))
            c.equal("precheck allowed", StageConflictPrecheck.allowed, StageConflictPrecheck.allowed)
            c.check(
                "precheck confirmation 包含原因",
                StageConflictPrecheck.needsConfirmation(message: "line 4") != StageConflictPrecheck.allowed
            )
        }
    }

    static func checkConflictMarkerPrecheck(_ c: Checker) async {
        await c.run("QuickCommit conflict precheck") {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-fixture-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }

            let cleanURL = root.appendingPathComponent("clean.swift")
            try "let value = 1\n".write(to: cleanURL, atomically: true, encoding: .utf8)
            c.equal("干净文件通过预检", ConflictMarkerScanner.scan(url: cleanURL), .clean)

            let markerURL = root.appendingPathComponent("conflict.swift")
            let less = String(repeating: "<", count: 7)
            let equal = String(repeating: "=", count: 7)
            let greater = String(repeating: ">", count: 7)
            let marked = "line1\n\(less) HEAD\nlet a = 1\n\(equal)\nlet a = 2\n\(greater) branch\n"
            try marked.write(to: markerURL, atomically: true, encoding: .utf8)
            let markerResult = ConflictMarkerScanner.scan(url: markerURL)
            if case .markersFound(let line, _) = markerResult {
                c.equal("冲突标记定位到行", line, 2)
            } else {
                c.check("冲突标记被识别", false)
            }

            let binaryURL = root.appendingPathComponent("binary.dat")
            try Data([0x00, 0x01, 0x02, 0x03]).write(to: binaryURL)
            c.equal("二进制文件返回 binary", ConflictMarkerScanner.scan(url: binaryURL), .binary)

            let nonUTF8URL = root.appendingPathComponent("legacy.txt")
            try Data([0xFF, 0xFE, 0xFD]).write(to: nonUTF8URL)
            if case .unknown = ConflictMarkerScanner.scan(url: nonUTF8URL) {
                c.check("无法解码文本返回 unknown", true)
            } else {
                c.check("无法解码文本返回 unknown", false)
            }

            let missingURL = root.appendingPathComponent("missing.swift")
            c.equal("缺失文件返回 missing", ConflictMarkerScanner.scan(url: missingURL), .missing)

            let largeURL = root.appendingPathComponent("large.txt")
            try String(repeating: "a", count: 200).write(to: largeURL, atomically: true, encoding: .utf8)
            if case .unknown = ConflictMarkerScanner.scan(url: largeURL, maxBytes: 100) {
                c.check("超过大小上限返回 unknown", true)
            } else {
                c.check("超过大小上限返回 unknown", false)
            }
        }
    }
}
