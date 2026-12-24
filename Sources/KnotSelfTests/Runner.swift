import Foundation

@main
struct SelfTestRunner {
    static func main() async {
        let checker = Checker()
        print("Knot self tests")
        print(String(repeating: "=", count: 40))

        await GitFoundationChecks.run(checker)
        await RepositoryScannerChecks.run(checker)
        await GitReadChecks.run(checker)
        await GitWriteChecks.run(checker)
        await ReleaseAutomationChecks.run(checker)
        await ReleaseMonitoringChecks.run(checker)
        await RepoKitChecks.run(checker)
        await QuickCommitChecks.run(checker)
        await WorktreeChecks.run(checker)
        await UpdateValidationChecks.run(checker)
        await PlatformKitChecks.run(checker)
        await ProjectRemarksChecks.run(checker)
        await ProjectGroupChecks.run(checker)
        await MergeReviewChecks.run(checker)
        await MergeReferenceChecks.run(checker)
        await MergeReviewModuleChecks.run(checker)
        await AIChecks.run(checker)
        await CloneProgressChecks.run(checker)

        let exitCode = checker.report()
        SelfTestRunner.cleanupTemporaryFixtures()
        exit(exitCode)
    }
}

extension SelfTestRunner {
    /// Removes fixture containers left behind by checks that failed before cleanup.
    static func cleanupTemporaryFixtures() {
        let fileManager = FileManager.default
        let temporary = fileManager.temporaryDirectory
        guard let entries = try? fileManager.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix("knot-fixture-") {
            try? fileManager.removeItem(at: entry)
        }
    }
}
