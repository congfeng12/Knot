import Foundation
import GitKit

/// Self checks for the merge code-review diff and hunk organizer.
public enum MergeReviewChecks {
    public static func run(_ c: Checker) async {
        await organizerChecks(c)
        await refSelectionChecks(c)
        await gitDiffChecks(c)
        await parserSafetyChecks(c)
    }

    // MARK: - Organizer

    private static func organizerChecks(_ c: Checker) async {
        await c.run("MergeReview organizer") {
            let newHelper = hunk(
                header: "@@ -10,1 +10,8 @@",
                section: "",
                added: [
                    "",
                    "func newHelper(value: Int) -> Int {",
                    "    let doubled = value * 2",
                    "    return doubled + 1",
                    "}",
                ]
            )
            let callerChange = hunk(
                header: "@@ -2,2 +2,3 @@",
                section: "func callSite()",
                added: ["    let result = newHelper(value: count)"],
                context: ["func callSite() {", "    let value = 1"]
            )
            let unrelated = hunk(
                header: "@@ -40,2 +47,3 @@",
                section: "func otherThing()",
                added: ["    print(\"unrelated\")"],
                context: ["func otherThing() {"]
            )
            let secondNew = hunk(
                header: "@@ -60,1 +68,5 @@",
                section: "",
                added: [
                    "def another_new_helper(input):",
                    "    return newHelper(input)",
                ]
            )
            let anotherCaller = hunk(
                header: "@@ -80,1 +88,2 @@",
                section: "func secondCallSite()",
                added: ["    _ = newHelper(2)"]
            )
            let file = FileDiff(
                oldPath: "Service.swift",
                newPath: "Service.swift",
                kind: .text,
                hunks: [callerChange, newHelper, unrelated, secondNew, anotherCaller]
            )
            let organized = MergeReviewOrganizer.organize([file])
            c.equal("organizer preserves file count", organized.count, 1)
            c.equal(
                "new method comes first, related edits follow immediately",
                organized.first?.hunks.map(\.header),
                [
                    newHelper.header,
                    callerChange.header,
                    anotherCaller.header,
                    secondNew.header,
                    unrelated.header,
                ]
            )
            c.equal("new method declaration is detected", MergeReviewOrganizer.addedDeclarationNames(in: newHelper), ["newHelper"])
            c.check("caller hunk is not a declaration", !MergeReviewOrganizer.isDeclarationHunk(callerChange))
            c.equal("python declaration is detected", MergeReviewOrganizer.addedDeclarationNames(in: secondNew), ["another_new_helper"])

            let hoisted = FileDiff(
                oldPath: "Old.swift",
                newPath: "New.swift",
                kind: .text,
                hunks: [unrelated, newHelper],
                isNewFile: true,
                isDeletedFile: false,
                oldMode: "100644",
                newMode: "100755",
                notice: "notice",
                isTruncated: true
            )
            let reordered = MergeReviewOrganizer.organize([hoisted]).first
            c.equal("file metadata is preserved", reordered?.oldPath, "Old.swift")
            c.equal("file new path is preserved", reordered?.newPath, "New.swift")
            c.equal("file mode is preserved", reordered?.newMode, "100755")
            c.equal("file notice is preserved", reordered?.notice, "notice")
            c.equal("file truncated flag is preserved", reordered?.isTruncated, true)
            c.equal("new method hunk moves before unrelated hunk", reordered?.hunks.first?.header, newHelper.header)

            c.equal("swift func is detected", names("    func loadData(from id: String) async throws -> Data {"), ["loadData"])
            c.equal("java method with modifier is detected", names("    public void handleRequest(Request request) {"), ["handleRequest"])
            c.equal("kotlin fun is detected", names("private fun refreshQuota(showLoading: Boolean) {"), ["refreshQuota"])
            c.equal("javascript function is detected", names("export async function fetchReport(id) {"), ["fetchReport"])
            c.equal("typescript arrow function is detected", names("const buildSummary = async (items) => {"), ["buildSummary"])
            c.equal("go receiver method is detected", names("func (s *Service) HandleRequest(ctx context.Context) error {"), ["HandleRequest"])
            c.equal("class declaration is detected", names("public final class MergeReviewSheet: View {"), ["MergeReviewSheet"])
            c.equal("control flow is not a declaration", names("    if (ready) {"), [])
            c.equal("function call alone is not a declaration", names("    newHelper(value: count)"), [])

            // Each new method must be immediately followed by its own related
            // edits before the next new method — not all declarations hoisted
            // together at the top.
            let firstDecl = hunk(
                header: "@@ -1,0 +1,4 @@",
                section: "",
                added: ["func firstNew() -> Int {", "    return 1", "}"]
            )
            let secondDecl = hunk(
                header: "@@ -20,0 +24,4 @@",
                section: "",
                added: ["func secondNew() -> Int {", "    return 2", "}"]
            )
            let thirdDecl = hunk(
                header: "@@ -40,0 +44,4 @@",
                section: "",
                added: ["func thirdNew() -> Int {", "    return 3", "}"]
            )
            let firstUse = hunk(
                header: "@@ -70,2 +74,3 @@",
                section: "func firstCaller()",
                added: ["    let value = firstNew()"]
            )
            let firstContextUse = hunk(
                header: "@@ -78,1 +82,2 @@",
                section: "func secondCaller()",
                added: ["    print(existing)"],
                context: ["    let existing = firstNew()"]
            )
            let secondUse = hunk(
                header: "@@ -90,2 +94,3 @@",
                section: "func secondCaller()",
                added: ["    _ = secondNew()"]
            )
            let thirdUse = hunk(
                header: "@@ -99,2 +103,3 @@",
                section: "func thirdCaller()",
                added: ["    _ = thirdNew()"]
            )
            let interleaved = FileDiff(
                oldPath: "Interleaved.swift",
                newPath: "Interleaved.swift",
                kind: .text,
                hunks: [firstUse, firstDecl, secondUse, secondDecl, firstContextUse, thirdUse, thirdDecl]
            )
            let interleavedOrder = MergeReviewOrganizer.organize([interleaved])
                .first?.hunks.map(\.header) ?? []
            c.equal(
                "each new method keeps its related hunks before the next declaration",
                interleavedOrder,
                [
                    firstDecl.header,
                    firstUse.header,
                    firstContextUse.header,
                    secondDecl.header,
                    secondUse.header,
                    thirdDecl.header,
                    thirdUse.header,
                ]
            )

            // Default (organize off) sort: change type first, then file name.
            let addedZ = FileDiff(oldPath: "Z.swift", newPath: "Z.swift", kind: .text, hunks: [], isNewFile: true)
            let modifiedA = FileDiff(oldPath: "A.swift", newPath: "A.swift", kind: .text, hunks: [])
            let modifiedB = FileDiff(oldPath: "B.swift", newPath: "B.swift", kind: .text, hunks: [])
            let renamed = FileDiff(oldPath: "Old.swift", newPath: "New.swift", kind: .text, hunks: [])
            let deleted = FileDiff(oldPath: "D.swift", newPath: "D.swift", kind: .text, hunks: [], isDeletedFile: true)
            let defaultOrder = MergeReviewOrganizer.sortByNameAndType([deleted, modifiedB, renamed, addedZ, modifiedA])
            c.equal(
                "default sort groups by change type then file name",
                defaultOrder.map(\.displayPath),
                ["Z.swift", "A.swift", "B.swift", "Old.swift → New.swift", "D.swift"]
            )

            // Organize-on file order puts files that add declarations first while
            // preserving default ordering inside each group.
            let declarationFile = FileDiff(
                oldPath: "Feature.swift",
                newPath: "Feature.swift",
                kind: .text,
                hunks: [firstDecl]
            )
            let plainFile = FileDiff(oldPath: "Plain.swift", newPath: "Plain.swift", kind: .text, hunks: [firstUse])
            let relevanceOrder = MergeReviewOrganizer.organize([plainFile, declarationFile])
            c.equal(
                "organize places new-declaration files before edit-only files",
                relevanceOrder.map(\.displayPath),
                ["Feature.swift", "Plain.swift"]
            )

            // Text/document files always sort after code files, whether
            // relevance organization is on or off.
            let markdownWithDeclaration = FileDiff(
                oldPath: "Notes.md",
                newPath: "Notes.md",
                kind: .text,
                hunks: [firstDecl],
                isNewFile: true
            )
            let codeFile = FileDiff(
                oldPath: "Service.swift",
                newPath: "Service.swift",
                kind: .text,
                hunks: [callerChange]
            )
            let textLastDefault = MergeReviewOrganizer.sortByNameAndType(
                [markdownWithDeclaration, codeFile]
            )
            c.equal(
                "default sort puts markdown after code despite added status",
                textLastDefault.map(\.displayPath),
                ["Service.swift", "Notes.md"]
            )
            let textLastOrganized = MergeReviewOrganizer.organize(
                [markdownWithDeclaration, codeFile]
            )
            c.equal(
                "relevance organize keeps text files after code files",
                textLastOrganized.map(\.displayPath),
                ["Service.swift", "Notes.md"]
            )
        }
    }

    private static func refSelectionChecks(_ c: Checker) async {
        await c.run("MergeReview remote default branch") {
            let masterOID = String(repeating: "a", count: 40)
            let staleMainOID = String(repeating: "b", count: 40)
            let refs = [
                RefInfo(
                    fullName: "refs/remotes/origin/HEAD",
                    shortName: "origin/HEAD",
                    oid: masterOID,
                    kind: .remoteBranch
                ),
                RefInfo(
                    fullName: "refs/remotes/origin/main",
                    shortName: "origin/main",
                    oid: staleMainOID,
                    kind: .remoteBranch
                ),
                RefInfo(
                    fullName: "refs/remotes/origin/master",
                    shortName: "origin/master",
                    oid: masterOID,
                    kind: .remoteBranch
                ),
            ]
            c.equal(
                "remote HEAD target beats a stale origin/main",
                RefSelection.remoteMainBranch(in: refs)?.shortName,
                "origin/master"
            )

            let fallbackRefs = Array(refs.dropFirst())
            c.equal(
                "fallback without remote HEAD prefers origin/main",
                RefSelection.remoteMainBranch(in: fallbackRefs)?.shortName,
                "origin/main"
            )
        }
    }

    private static func names(_ line: String) -> [String] {
        let hunk = DiffHunk(
            header: "@@ -1,0 +1,1 @@",
            oldStart: 1,
            oldCount: 0,
            newStart: 1,
            newCount: 1,
            section: "",
            lines: [DiffLine(kind: .addition, text: line, newLineNumber: 1)]
        )
        return MergeReviewOrganizer.addedDeclarationNames(in: hunk)
    }

    private static func hunk(
        header: String,
        section: String,
        added: [String] = [],
        removed: [String] = [],
        context: [String] = []
    ) -> DiffHunk {
        var lines: [DiffLine] = []
        for text in context {
            lines.append(DiffLine(kind: .context, text: text, oldLineNumber: 1, newLineNumber: 1))
        }
        for text in removed {
            lines.append(DiffLine(kind: .deletion, text: text, oldLineNumber: 1))
        }
        for text in added {
            lines.append(DiffLine(kind: .addition, text: text, newLineNumber: 1))
        }
        return DiffHunk(
            header: header,
            oldStart: 1,
            oldCount: max(removed.count + context.count, 1),
            newStart: 1,
            newCount: max(added.count + context.count, 1),
            section: section,
            lines: lines
        )
    }

    // MARK: - Git integration

    private static func gitDiffChecks(_ c: Checker) async {
        await c.run("MergeReview git diff") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            let filler = (1...24).map { "// filler \($0)" }.joined(separator: "\n")
            try fixture.write("Service.swift", "func existing() {\n}\n")
            try fixture.write(
                "Hunks.swift",
                """
                func caller() {
                    print("before")
                }

                \(filler)

                func tail() {
                    print("tail")
                }
                """
            )
            try await fixture.commitAll("base")
            try await fixture.gitChecked(["checkout", "-b", "feature"])
            try fixture.write(
                "Service.swift",
                """
                func existing() {
                }

                func newFeature() {
                    print("hi")
                }
                """
            )
            try fixture.write(
                "Hunks.swift",
                """
                func caller() {
                    let value = newHelper()
                    print(value)
                }

                \(filler)

                func newHelper() -> Int {
                    return 1
                }

                func tail() {
                    print("tail")
                }
                """
            )
            try await fixture.commitAll("add feature")
            try await fixture.gitChecked(["checkout", "main"])
            try fixture.write("Other.txt", "main change\n")
            try await fixture.commitAll("main change")

            let repo = try await fixture.repository()
            let review = try await repo.mergeReviewDiff(source: "feature", target: "main")
            c.check("merge review finds a merge base", review.hasMergeBase)
            c.check("merge review stores merge base oid", review.mergeBase?.isEmpty == false)
            c.equal("merge review counts source commits", review.commitCount, 1)
            c.equal(
                "merge review lists only source-side files",
                review.files.map(\.displayPath).sorted(),
                ["Hunks.swift", "Service.swift"]
            )
            let serviceReview = review.files.first { $0.displayPath == "Service.swift" }
            c.check("merge review diff contains new method", serviceReview?.hunks.contains { hunk in
                hunk.lines.contains { $0.kind == .addition && $0.text.contains("func newFeature") }
            } == true)
            if let hunksFile = review.files.first(where: { $0.displayPath == "Hunks.swift" }) {
                c.equal("git split the spaced changes into two hunks", hunksFile.hunks.count, 2)
                let organizedFile = MergeReviewOrganizer.organize([hunksFile]).first
                let firstHunk = organizedFile?.hunks.first
                let firstHasNewMethod = firstHunk?.lines.contains {
                    $0.kind == .addition && $0.text.contains("func newHelper")
                } ?? false
                c.check("new method hunk is moved above its caller modification", firstHasNewMethod)
                c.check("caller modification follows as the related hunk", organizedFile?.hunks.last?.lines.contains {
                    $0.kind == .addition && $0.text.contains("newHelper()")
                } == true)
            } else {
                c.check("Hunks.swift diff exists", false)
            }
            c.equal("merge review source oid is resolved", review.sourceOID.isEmpty, false)
            c.equal("merge review target oid is resolved", review.targetOID.isEmpty, false)

            let empty = try await repo.mergeReviewDiff(source: "main", target: "main")
            c.equal("same branch review has no files", empty.files.count, 0)
            c.equal("same branch review has zero commits", empty.commitCount, 0)
            c.equal("same branch review still has merge base", empty.hasMergeBase, true)
        }
    }

    private static func parserSafetyChecks(_ c: Checker) async {
        await c.run("DiffParser malformed hunk safety") {
            let malformed = """
            diff --git a/a.txt b/a.txt
            --- a/a.txt
            +++ b/a.txt
            @@ -9223372036854775807,9223372036854775807 +9223372036854775807,9223372036854775807 @@
            +hello
            """
            var rejected = false
            do {
                let files = try DiffParser.parse(Data(malformed.utf8))
                rejected = files.allSatisfy { $0.hunks.isEmpty }
            } catch {
                rejected = true
            }
            c.check("malformed hunk header is rejected without trapping", rejected)

            let negative = """
            diff --git a/a.txt b/a.txt
            --- a/a.txt
            +++ b/a.txt
            @@ -1,-2 +1,3 @@
            +hello
            """
            var negativeRejected = false
            do {
                let files = try DiffParser.parse(Data(negative.utf8))
                negativeRejected = files.allSatisfy { $0.hunks.isEmpty }
            } catch {
                negativeRejected = true
            }
            c.check("negative hunk count is rejected without trapping", negativeRejected)
        }
    }
}
