import Foundation
import GitKit

/// Self checks for the AI-assisted merge-review reference tree and file
/// topology analyzer, plus the lightweight declaration parser.
public enum MergeReferenceChecks {
    public static func run(_ c: Checker) async {
        await parserChecks(c)
        await analyzerChecks(c)
    }

    private static func parserChecks(_ c: Checker) async {
        await c.run("SourceReferenceParser") {
            let swiftText = """
            import Foundation

            // func commentedOut() {
            struct Sample {
                func first(_ value: Int) -> Int {
                    if value > 0 {
                        return value
                    }
                    return 0
                }

                func second() async throws -> String {
                    let text = "func notADeclaration()"
                    return text
                }
            }
            """
            let parsed = SourceReferenceParser.parseFile(text: swiftText, path: "Sample.swift")
            c.check("Swift parser finds methods and type", parsed.declarations.contains { $0.name == "Sample" && $0.kind == .type })
            let first = parsed.declarations.first { $0.name == "first" }
            c.check("Swift method range starts at declaration line", first?.startLine == 5)
            c.check("Swift method range covers nested braces", first?.endLine == 10)
            c.equal(
                "enclosing declaration picks method over type",
                SourceReferenceParser.enclosingDeclaration(line: 7, declarations: parsed.declarations)?.name,
                "first"
            )
            c.check("comment and string declarations are ignored", !parsed.declarations.contains { $0.name == "notADeclaration" || $0.name == "commentedOut" })

            let pythonText = """
            class Service:
                def first(self):
                    return 1

                async def second(self):
                    return self.first()
            """
            let python = SourceReferenceParser.parseFile(text: pythonText, path: "service.py")
            let second = python.declarations.first { $0.name == "second" }
            c.equal("Python indentation block end", second?.endLine, 6)
            c.equal(
                "Python enclosing declaration",
                SourceReferenceParser.enclosingDeclaration(line: 6, declarations: python.declarations)?.name,
                "second"
            )

            c.check("only code extensions are analyzable", SourceReferenceParser.isAnalyzableFile(path: "Sources/A.swift"))
            c.check("markdown is not analyzable", !SourceReferenceParser.isAnalyzableFile(path: "README.md"))

            let initText = """
            final class Sample {
                init(value: Int) {
                    print(value)
                }

                deinit {
                    print("done")
                }
            }
            """
            let initParsed = SourceReferenceParser.parseFile(text: initText, path: "Sample.swift")
            c.check(
                "Swift init and deinit are detected as methods",
                initParsed.declarations.contains { $0.name == "init" && $0.kind == .method }
                    && initParsed.declarations.contains { $0.name == "deinit" && $0.kind == .method }
            )
            let multilineText = """
            let text = \"\"\"
            func insideString() {
                print(\"}\")
            }
            \"\"\"
            /* outer
            /* nested */
            func hiddenInComment() {
            }
            */
            func visibleAfterMultiline() {
                print(\"ok\")
            }
            """
            let multilineParsed = SourceReferenceParser.parseFile(text: multilineText, path: "Multiline.swift")
            c.check(
                "Swift multiline strings and nested comments do not hide real declarations",
                multilineParsed.declarations.contains { $0.name == "visibleAfterMultiline" }
                    && !multilineParsed.declarations.contains { $0.name == "insideString" }
                    && !multilineParsed.declarations.contains { $0.name == "hiddenInComment" }
            )
            let overloadText = """
            func parse(_ value: Int) -> Int {
                return value
            }
            func parse(_ value: String) -> String {
                return value
            }
            """
            let overloadParsed = SourceReferenceParser.parseFile(text: overloadText, path: "Overload.swift")
            let overloadDeclarations = overloadParsed.declarations.filter { $0.name == "parse" }
            c.equal("Overloaded methods keep separate declarations", overloadDeclarations.count, 2)
            c.check(
                "Overloaded method signatures differ",
                Set(overloadDeclarations.map(\.signature)).count == 2
            )
            let stringText = """
            func withBraces() {
                let marker = "}"
                print("still inside // not comment")
            }
            func afterString() {
                print("ok")
            }
            """
            let stringParsed = SourceReferenceParser.parseFile(text: stringText, path: "Strings.swift")
            let bracesMethod = stringParsed.declarations.first { $0.name == "withBraces" }
            c.check(
                "普通字符串中的括号和注释不截断声明范围",
                bracesMethod?.endLine == 4
                    && stringParsed.declarations.contains { $0.name == "afterString" }
            )
            let templateText = #"""
            const first = `a \` b`
            function afterTemplate() {
                return 1
            }
            """#
            let templateParsed = SourceReferenceParser.parseFile(
                text: templateText,
                path: "template.js"
            )
            c.check(
                "JS 模板字符串转义反引号不隐藏后续声明",
                templateParsed.declarations.contains { $0.name == "afterTemplate" }
            )
            c.equal(
                "identifier tokenizer handles $ and underscore",
                SourceReferenceParser.identifiers(in: "let total = $foo_bar + other_1"),
                ["let", "total", "$foo_bar", "other_1"]
            )
            let counts = SourceReferenceParser.identifierCounts(in: "compute() + compute() + other")
            c.equal("identifierCounts counts repeated occurrences", counts["compute"], 2)
            c.equal("identifierCounts counts single occurrence", counts["other"], 1)
            c.check(
                "Swift attributed import is recognized as import",
                SourceReferenceParser.isImportOrPackageLine("@testable import compute")
            )
            c.check(
                "Python from-import is recognized as import",
                SourceReferenceParser.isImportOrPackageLine("from pkg.module import compute, other")
            )
            c.check(
                "C# using directive is recognized as import",
                SourceReferenceParser.isImportOrPackageLine("using System.Text;")
            )
            c.check(
                "C# using statement is not treated as import",
                !SourceReferenceParser.isImportOrPackageLine("using (var item = compute())")
            )
            c.check(
                "Normal call is not treated as import",
                !SourceReferenceParser.isImportOrPackageLine("return compute()")
            )
        }
    }

    private static func analyzerChecks(_ c: Checker) async {
        await c.run("MergeReference analyzer") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            try fixture.write(
                "Sources/Target.swift",
                "func target() {\n    print(\"old\")\n}\n"
            )
            try fixture.write(
                "Sources/Caller.swift",
                "func directCaller() {\n    target()\n}\n"
            )
            try fixture.write(
                "Sources/中文调用.swift",
                "func chineseCaller() {\n    target()\n}\n"
            )
            for level in 2...11 {
                let previous = level == 2 ? "directCaller" : "level\(level - 1)"
                try fixture.write(
                    "Sources/Level\(level).swift",
                    "func level\(level)() {\n    \(previous)()\n}\n"
                )
            }
            try await fixture.commitAll("base")

            try await fixture.gitChecked(["checkout", "-b", "feature"])
            try fixture.write(
                "Sources/Target.swift",
                "func target() {\n    print(\"new\")\n}\n"
            )
            try fixture.write(
                "Sources/Caller.swift",
                "func directCaller() {\n    print(\"changed\")\n    target()\n}\n"
            )
            try fixture.write(
                "Sources/Level2.swift",
                "func level2() {\n    print(\"changed\")\n    directCaller()\n}\n"
            )
            try fixture.write(
                "Sources/Level3.swift",
                "func level3() {\n    print(\"changed\")\n    level2()\n}\n"
            )
            try await fixture.commitAll("feature changes")

            let repository = try await fixture.repository()
            let review = try await repository.mergeReviewDiff(source: "feature", target: "main")
            let analysis = try await repository.mergeReferenceAnalysis(for: review)

            c.check("modified methods become roots", analysis.tree.modifiedRootCount >= 4)
            let rootNames = Set(analysis.tree.nodes.filter { $0.depth == 0 }.map(\.symbol.name))
            c.check("target root detected", rootNames.contains("target"))
            c.check("caller root detected", rootNames.contains("directCaller"))
            c.check(
                "non-ASCII caller path is discovered through git grep",
                analysis.tree.nodes.contains { $0.symbol.name == "chineseCaller" }
            )
            c.check("level2 root detected", rootNames.contains("level2"))

            c.check("reference tree supports at least 10 levels", analysis.tree.maxDepth >= 10)
            let deepLevel10 = analysis.tree.nodes.first {
                $0.symbol.name == "level10" && $0.depth >= 10
            }
            c.check("10th reference level exists", deepLevel10 != nil)
            let deepLevel11 = analysis.tree.nodes.first {
                $0.symbol.name == "level11" && $0.depth >= 11
            }
            c.check("11th reference level exists", deepLevel11 != nil)

            let targetRoot = analysis.tree.nodes.first {
                $0.depth == 0 && $0.symbol.name == "target" && $0.symbol.filePath == "Sources/Target.swift"
            }
            c.check("target root lists descendant files", (targetRoot?.descendantFileCount ?? 0) >= 10)
            c.check("target root lists direct caller", (targetRoot?.directChildCount ?? 0) >= 1)
            if let callerChildID = targetRoot?.childrenIDs.first,
               let callerChild = analysis.tree.node(for: callerChildID) {
                c.equal("direct caller symbol", callerChild.symbol.name, "directCaller")
                c.equal("direct caller depth", callerChild.depth, 1)
            }

            let topology = analysis.fileTopology
            c.check("file topology contains modified files", topology.nodes.count >= 4)
            c.check(
                "file topology links target to caller",
                topology.edges.contains {
                    $0.fromFile == "Sources/Target.swift"
                        && $0.toFile == "Sources/Caller.swift"
                        && $0.referenceCount >= 1
                }
            )
            c.check(
                "file topology links caller to level2",
                topology.edges.contains {
                    $0.fromFile == "Sources/Caller.swift"
                        && $0.toFile == "Sources/Level2.swift"
                }
            )
            let targetFileNode = topology.nodes.first { $0.id == "Sources/Target.swift" }
            c.check("file topology shows descendant files", (targetFileNode?.descendantFileCount ?? 0) >= 3)
            c.check("file topology is not truncated for small fixture", !analysis.isTruncated)
        }

        await c.run("MergeReference local shadowing and counts") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            try fixture.write(
                "Sources/Decl.swift",
                "func compute() -> Int {\n    return 1\n}\n"
            )
            try fixture.write(
                "Sources/Local.swift",
                "func compute() -> Int {\n    return 2\n}\n\nfunc localCaller() -> Int {\n    return compute()\n}\n"
            )
            try fixture.write(
                "Sources/Counted.swift",
                "func useCompute() -> Int {\n    return compute()\n}\n"
            )
            try fixture.write(
                "Sources/Imported.swift",
                "import compute\n\nfunc importedCaller() -> Int {\n    return 0\n}\n"
            )
            try await fixture.commitAll("base")

            try await fixture.gitChecked(["checkout", "-b", "feature"])
            try fixture.write(
                "Sources/Decl.swift",
                "func compute() -> Int {\n    return 3\n}\n"
            )
            try fixture.write(
                "Sources/Local.swift",
                "func compute() -> Int {\n    return 2\n}\n\nfunc localCaller() -> Int {\n    print(\"local\")\n    return compute()\n}\n"
            )
            try fixture.write(
                "Sources/Counted.swift",
                "func useCompute() -> Int {\n    return compute() + compute()\n}\n"
            )
            try fixture.write(
                "Sources/Imported.swift",
                "import compute\n\nfunc importedCaller() -> Int {\n    return 1\n}\n"
            )
            try await fixture.commitAll("feature changes")

            let repository = try await fixture.repository()
            let review = try await repository.mergeReviewDiff(source: "feature", target: "main")
            let analysis = try await repository.mergeReferenceAnalysis(for: review)
            let topology = analysis.fileTopology

            c.check(
                "file topology links Decl to Counted with both occurrences",
                topology.edges.contains {
                    $0.fromFile == "Sources/Decl.swift"
                        && $0.toFile == "Sources/Counted.swift"
                        && $0.referenceCount == 2
                }
            )
            c.check(
                "same-name local declaration does not create false cross-file edge",
                !topology.edges.contains {
                    $0.fromFile == "Sources/Decl.swift" && $0.toFile == "Sources/Local.swift"
                }
            )
            c.check(
                "import line does not create false file edge",
                !topology.edges.contains { $0.toFile == "Sources/Imported.swift" }
            )
            let computeRoot = analysis.tree.nodes.first {
                $0.depth == 0
                    && $0.symbol.name == "compute"
                    && $0.symbol.filePath == "Sources/Decl.swift"
            }
            c.check(
                "same-file caller resolves locally instead of linking to other file's declaration",
                !analysis.tree.nodes.contains {
                    $0.depth > 0
                        && $0.symbol.name == "localCaller"
                        && $0.symbol.filePath == "Sources/Local.swift"
                }
            )
            c.check(
                "other-file caller is still linked to modified declaration",
                analysis.tree.nodes.contains {
                    $0.depth == 1
                        && $0.symbol.name == "useCompute"
                        && $0.symbol.filePath == "Sources/Counted.swift"
                }
                    && (computeRoot?.directChildCount ?? 0) >= 1
            )
            c.check(
                "import line does not create top-level reference node",
                !analysis.tree.nodes.contains {
                    $0.symbol.kind == .topLevel
                        && $0.symbol.filePath == "Sources/Imported.swift"
                }
            )
        }
    }
}
