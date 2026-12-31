import Foundation
import GitKit

/// Self checks for the local, AI-free module review workspace builder.
public enum MergeReviewModuleChecks {
    public static func run(_ c: Checker) async {
        await c.run("MergeReviewModuleWorkspace") {
            let groupInitPath = "demo-core/src/main/java/com/acme/core/task/GroupInit.java"
            let groupTestPath = "demo-core/src/test/java/com/acme/core/task/GroupInitTest.java"
            let exportPath = "demo-core/src/main/java/com/acme/core/excel/ExportService.java"
            let sqlPath = "sql/init_project.sql"

            let longHunk = makeHunk(
                header: "@@ -1,0 +1,20 @@",
                lines: (1...20).map { number in
                    DiffLine(
                        kind: .addition,
                        text: "line \(String(number)) content for module review",
                        newLineNumber: number
                    )
                }
            )
            let secondHunk = makeHunk(
                header: "@@ -30,2 +31,3 @@",
                lines: [
                    DiffLine(kind: .context, text: "context", oldLineNumber: 30, newLineNumber: 31),
                    DiffLine(kind: .deletion, text: "old line", oldLineNumber: 31),
                    DiffLine(kind: .addition, text: "new line", newLineNumber: 32),
                ]
            )
            let thirdHunk = makeHunk(
                header: "@@ -60,1 +61,2 @@",
                lines: [DiffLine(kind: .addition, text: "tail", newLineNumber: 62)]
            )
            let groupInit = FileDiff(
                oldPath: groupInitPath,
                newPath: groupInitPath,
                kind: .text,
                hunks: [longHunk, secondHunk, thirdHunk],
                isNewFile: true
            )
            let groupTest = FileDiff(
                oldPath: groupTestPath,
                newPath: groupTestPath,
                kind: .text,
                hunks: [secondHunk]
            )
            let exportFile = FileDiff(
                oldPath: exportPath,
                newPath: exportPath,
                kind: .text,
                hunks: [thirdHunk]
            )
            let sqlFile = FileDiff(
                oldPath: sqlPath,
                newPath: sqlPath,
                kind: .text,
                hunks: [thirdHunk],
                isNewFile: true
            )

            let rootID = "r0"
            let callerModifiedID = "r0.c0"
            let callerUnmodifiedID = "r0.c1"
            let rootSymbol = MergeReferenceSymbol(
                id: "group-root",
                filePath: groupInitPath,
                name: "taskGroupPageData",
                kind: .method,
                startLine: 10,
                endLine: 80,
                isModified: true,
                isInModifiedFile: true
            )
            let callerModified = MergeReferenceSymbol(
                id: "caller-modified",
                filePath: exportPath,
                name: "writeExport",
                kind: .method,
                startLine: 40,
                endLine: 60,
                isModified: false,
                isInModifiedFile: true
            )
            let callerUnmodified = MergeReferenceSymbol(
                id: "caller-unmodified",
                filePath: "src/unmodified/ExternalCaller.java",
                name: "externalCaller",
                kind: .method,
                startLine: 5,
                endLine: 12,
                isModified: false,
                isInModifiedFile: false
            )
            let callerSameModule = MergeReferenceSymbol(
                id: "caller-same-module",
                filePath: groupTestPath,
                name: "groupTest",
                kind: .method,
                startLine: 1,
                endLine: 20,
                isModified: false,
                isInModifiedFile: true
            )
            let rootNode = MergeReferenceTreeNode(
                id: rootID,
                symbol: rootSymbol,
                parentID: nil,
                depth: 0,
                childrenIDs: [callerModifiedID, callerUnmodifiedID, "r0.c2"],
                directChildCount: 3,
                descendantFileCount: 3,
                descendantNodeCount: 3
            )
            let modifiedCallerNode = MergeReferenceTreeNode(
                id: callerModifiedID,
                symbol: callerModified,
                parentID: rootID,
                depth: 1,
                childrenIDs: [],
                directChildCount: 0,
                descendantFileCount: 0,
                descendantNodeCount: 0
            )
            let unmodifiedCallerNode = MergeReferenceTreeNode(
                id: callerUnmodifiedID,
                symbol: callerUnmodified,
                parentID: rootID,
                depth: 1,
                childrenIDs: [],
                directChildCount: 0,
                descendantFileCount: 0,
                descendantNodeCount: 0
            )
            let sameModuleCallerNode = MergeReferenceTreeNode(
                id: "r0.c2",
                symbol: callerSameModule,
                parentID: rootID,
                depth: 1,
                childrenIDs: [],
                directChildCount: 0,
                descendantFileCount: 0,
                descendantNodeCount: 0
            )
            let tree = MergeReferenceTree(
                nodes: [
                    rootNode,
                    modifiedCallerNode,
                    unmodifiedCallerNode,
                    sameModuleCallerNode,
                ],
                rootIDs: [rootID],
                modifiedRootCount: 1,
                maxDepth: 1,
                isTruncated: false
            )
            let topology = MergeFileReferenceTopology(
                nodes: [
                    MergeFileReferenceNode(
                        id: groupInitPath,
                        filePath: groupInitPath,
                        modifiedSymbolCount: 1,
                        descendantFileCount: 1,
                        layer: 0,
                        isCodeFile: true
                    ),
                    MergeFileReferenceNode(
                        id: exportPath,
                        filePath: exportPath,
                        modifiedSymbolCount: 0,
                        descendantFileCount: 0,
                        layer: 1,
                        isCodeFile: true
                    ),
                ],
                edges: [
                    MergeFileReferenceEdge(fromFile: groupInitPath, toFile: exportPath, referenceCount: 3)
                ],
                omittedFileCount: 0,
                isTruncated: false
            )
            let testModifiedSymbol = MergeReferenceSymbol(
                id: "test-root",
                filePath: groupTestPath,
                name: "groupInitTest",
                kind: .method,
                startLine: 12,
                endLine: 18,
                isModified: true,
                isInModifiedFile: true
            )
            let analysis = MergeReferenceAnalysis(
                tree: tree,
                fileTopology: topology,
                modifiedFileCount: 4,
                isTruncated: false,
                modifiedSymbols: [rootSymbol, testModifiedSymbol]
            )

            let workspace = MergeReviewModuleBuilder.build(
                files: [groupInit, groupTest, exportFile, sqlFile],
                analysis: analysis
            )
            c.equal("模块总数按路径聚合", workspace.modules.count, 3)
            c.equal("全部文件进入工作台", workspace.totalFileCount, 4)
            c.equal("修改声明总数", workspace.totalModifiedDeclarationCount, 2)

            let taskModule = workspace.modules.first { $0.title == "任务与项目分组" }
            c.check("任务源码与测试归入同一模块", taskModule?.files.count == 2)
            c.equal(
                "模块按入口/核心/适配/模型/测试顺序排序",
                workspace.modules.first?.title,
                "任务与项目分组"
            )
            c.equal(
                "入口文件排在测试与支持文件之前",
                taskModule?.files.map(\.displayPath),
                [groupInitPath, groupTestPath]
            )
            let entryFile = taskModule?.files.first
            c.equal("入口角色识别", entryFile?.role, .entry)
            c.equal("修改根符号提取", entryFile?.modifiedSymbols.map(\.name), ["taskGroupPageData"])
            c.equal("入口文件修改声明数量", entryFile?.modifiedDeclarationCount, 1)
            c.equal(
                "树预算截断时仍保留全部修改根符号所对应的文件声明",
                taskModule?.files.last?.modifiedSymbols.map(\.name),
                ["groupInitTest"]
            )
            c.equal(
                "文件直接修改调用方",
                entryFile?.modifiedCallerFiles,
                [exportPath, groupTestPath]
            )
            c.equal(
                "文件直接未修改调用方",
                entryFile?.unmodifiedCallerFiles,
                ["src/unmodified/ExternalCaller.java"]
            )
            c.equal("拓扑下级文件数透传", entryFile?.descendantFileCount, 1)
            c.equal(
                "模块级调用方排除同模块文件",
                taskModule?.modifiedCallerFiles,
                [exportPath]
            )
            c.equal(
                "模块级未修改调用方保留",
                taskModule?.unmodifiedCallerFiles,
                ["src/unmodified/ExternalCaller.java"]
            )
            c.equal(
                "测试文件识别为支持角色",
                taskModule?.files.last?.role,
                .support
            )
            c.equal(
                "跨文件声明方→引用方存在时，纯引用修改文件识别为调用适配",
                workspace.modules.first { $0.title == "导出与报表" }?.files.first?.role,
                .adapter
            )

            c.equal("SQL 归类为支持模块", workspace.modules.last?.title, "数据库迁移")
            c.equal("SQL 模块角色", workspace.modules.last?.files.first?.role, .support)

            c.check("内嵌片段最多 2 块", (entryFile?.snippets.count ?? 0) <= 2 && !(entryFile?.snippets.isEmpty ?? true))
            c.equal("内嵌片段行数上限 14", entryFile?.snippets.reduce(0) { $0 + $1.lines.count }, 14)
            c.check("折叠片段记录省略行数", (entryFile?.omittedLineCount ?? 0) > 0)
            c.equal("折叠片段记录省略块数", entryFile?.omittedHunkCount, 2)
            c.equal("新增文件元数据保留", entryFile?.file.isNewFile, true)
        }

        await c.run("MergeReviewModuleClassification") {
            func diff(_ path: String) -> FileDiff {
                FileDiff(oldPath: path, newPath: path, kind: .text, hunks: [])
            }

            let single = MergeReviewModuleBuilder.build(
                files: [
                    diff("demo-core/src/main/java/com/acme/core/payment/service/impl/PaymentServiceImpl.java"),
                ]
            )
            c.equal("单文件深包不会归类到 impl 叶子目录", single.modules.first?.title, "payment / service")
            c.equal("单文件保留唯一模块", single.modules.count, 1)

            let domainFiles = [
                diff("dingteam-apps-perf-core/src/main/java/com/dingteam/apps/perf/core/ai/scoring/service/impl/AiScoreValidateServiceImpl.java"),
                diff("dingteam-apps-perf-core/src/main/java/com/dingteam/apps/perf/core/ai/scoring/support/AiScoreCalcSupport.java"),
                diff("dingteam-apps-perf-core/src/test/java/com/dingteam/apps/perf/core/ai/scoring/AiScoreValidateServiceTest.java"),
                diff("dingteam-apps-perf-core/src/main/java/com/dingteam/apps/perf/core/check/service/CheckStepTaskItemValueService.java"),
                diff("dingteam-apps-perf-core/src/main/java/com/dingteam/apps/perf/core/check/workflow/core/impl/RunTimeServiceImpl.java"),
                diff("dingteam-apps-perf-core/src/main/java/com/dingteam/apps/perf/core/check/workflow/model/result/AbstractResultStep.java"),
            ]
            let domainWorkspace = MergeReviewModuleBuilder.build(files: domainFiles)
            let titles = Set(domainWorkspace.modules.map(\.title))
            c.equal(
                "按域名+子域拆分评审模块",
                titles,
                ["ai / scoring", "check / service", "check / workflow"]
            )
            let aiModule = domainWorkspace.modules.first { $0.title == "ai / scoring" }
            c.equal("同域源码与测试归入同一模块", aiModule?.files.count, 3)
            let aiSupport = aiModule?.files.first {
                $0.filePath.hasSuffix("AiScoreCalcSupport.java")
            }
            c.equal("支持目录/类型识别为支持角色", aiSupport?.role, .support)

            let frontend = MergeReviewModuleBuilder.build(
                files: [
                    diff("frontend/src/views/user/UserList.vue"),
                    diff("frontend/src/views/order/OrderList.vue"),
                    diff("frontend/src/api/user.ts"),
                ]
            )
            let frontendTitles = Set(frontend.modules.map(\.title))
            c.equal(
                "前端仓库按功能目录分组而非全部归到 src",
                frontendTitles,
                ["frontend / user", "frontend / order", "frontend / API / 接口"]
            )

            let swiftPM = MergeReviewModuleBuilder.build(
                files: [
                    diff("Sources/Knot/Views/ReviewView.swift"),
                    diff("Sources/Knot/State/ReviewState.swift"),
                    diff("Sources/GitKit/Engine.swift"),
                ]
            )
            let swiftTitles = Set(swiftPM.modules.map(\.title))
            c.equal(
                "SwiftPM 按 target 与子目录分组",
                swiftTitles,
                ["Knot / Views", "Knot / State", "GitKit"]
            )
        }
    }

    private static func makeHunk(header: String, lines: [DiffLine]) -> DiffHunk {
        DiffHunk(
            header: header,
            oldStart: 1,
            oldCount: 0,
            newStart: 1,
            newCount: lines.filter { $0.kind == .addition }.count,
            section: "",
            lines: lines
        )
    }
}
