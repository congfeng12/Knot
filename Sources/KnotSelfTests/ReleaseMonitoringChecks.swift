import Foundation
import GitKit
import PlatformKit

/// Self checks for Argo CD release monitoring and persistent merge-review viewed state.
public enum ReleaseMonitoringChecks {
    public static func run(_ c: Checker) async {
        await c.run("ArgoCDDeploymentMonitoring") {
            let applicationJSON = """
            {
              "metadata": { "name": "nova-api" },
              "status": {
                "sync": { "status": "OutOfSync" },
                "health": { "status": "Progressing" },
                "operationState": { "phase": "Running", "message": "Syncing" },
                "summary": { "images": ["registry.example.com/nova-api:1.2.3"] }
              }
            }
            """
            if let snapshot = ArgoCDApplicationSnapshot.parse(
                applicationData: Data(applicationJSON.utf8)
            ) {
                c.equal("解析 Argo CD 应用名", snapshot.name, "nova-api")
                c.equal("解析 Argo CD 同步状态", snapshot.syncStatus, "OutOfSync")
                c.equal("解析 Argo CD 健康状态", snapshot.healthStatus, "Progressing")
                c.equal("解析 Argo CD 操作阶段", snapshot.operationPhase, "Running")
                c.equal(
                    "未同步应用等待中",
                    snapshot.deploymentReadiness(targetName: ""),
                    .waiting(.notSynced("OutOfSync"))
                )
            } else {
                c.check("解析 Argo CD 应用状态", false)
            }

            let healthyApplicationJSON = """
            {
              "metadata": { "name": "nova-api" },
              "status": {
                "sync": { "status": "Synced" },
                "health": { "status": "Healthy" },
                "operationState": { "phase": "Succeeded" },
                "summary": { "images": ["registry.example.com/nova-api:1.2.3"] },
                "resources": [
                  {
                    "kind": "Deployment",
                    "name": "nova-api",
                    "namespace": "test",
                    "status": "Synced",
                    "health": { "status": "Healthy" },
                    "images": ["registry.example.com/nova-api:1.2.3"]
                  }
                ]
              }
            }
            """
            if let snapshot = ArgoCDApplicationSnapshot.parse(
                applicationData: Data(healthyApplicationJSON.utf8)
            ) {
                c.equal(
                    "无容器过滤且应用健康时部署就绪",
                    snapshot.deploymentReadiness(targetName: ""),
                    .ready
                )
                c.equal(
                    "匹配镜像/工作负载名称后容器就绪",
                    snapshot.deploymentReadiness(targetName: "nova-api"),
                    .ready
                )
                c.equal(
                    "未匹配到目标容器时继续等待",
                    snapshot.deploymentReadiness(targetName: "worker"),
                    .waiting(.waitingTarget("worker"))
                )
                c.equal(
                    "镜像标签可匹配容器关键字",
                    snapshot.deploymentReadiness(targetName: "1.2.3"),
                    .ready
                )
            } else {
                c.check("解析健康 Argo CD 应用状态", false)
            }

            let resourceTreeJSON = """
            {
              "nodes": [
                {
                  "kind": "Pod",
                  "name": "nova-api-7d9c",
                  "namespace": "test",
                  "health": { "status": "Healthy" },
                  "images": ["registry.example.com/nova-api:1.2.3"]
                }
              ]
            }
            """
            if let snapshot = ArgoCDApplicationSnapshot.parse(
                applicationData: Data(healthyApplicationJSON.utf8),
                resourceTreeData: Data(resourceTreeJSON.utf8)
            ) {
                c.equal(
                    "资源树 Pod 健康时目标容器就绪",
                    snapshot.deploymentReadiness(targetName: "nova-api"),
                    .ready
                )
                c.check(
                    "资源树节点合并到应用资源列表",
                    snapshot.resources.contains { $0.kind == "Pod" && $0.name == "nova-api-7d9c" }
                )
            } else {
                c.check("合并 Argo CD 资源树节点", false)
            }

            let oldPodTreeJSON = """
            {
              "nodes": [
                {
                  "kind": "Pod",
                  "name": "nova-api-old-1111",
                  "namespace": "test",
                  "health": { "status": "Healthy" },
                  "createdAt": "2026-12-24T08:00:00Z"
                }
              ]
            }
            """
            if let snapshot = ArgoCDApplicationSnapshot.parse(
                applicationData: Data(healthyApplicationJSON.utf8),
                resourceTreeData: Data(oldPodTreeJSON.utf8)
            ) {
                let monitorStart = ISO8601DateFormatter().date(from: "2026-12-24T09:00:00Z")!
                c.equal(
                    "仅存在发布前的旧 Pod 时继续等待新容器",
                    snapshot.deploymentReadiness(targetName: "nova-api", notBefore: monitorStart),
                    .waiting(.waitingFreshTarget("nova-api"))
                )
            } else {
                c.check("解析旧 Pod 资源树", false)
            }

            let freshPodTreeJSON = """
            {
              "nodes": [
                {
                  "kind": "Pod",
                  "name": "nova-api-new-2222",
                  "namespace": "test",
                  "health": { "status": "Healthy" },
                  "createdAt": "2026-12-24T09:01:00Z"
                }
              ]
            }
            """
            if let snapshot = ArgoCDApplicationSnapshot.parse(
                applicationData: Data(healthyApplicationJSON.utf8),
                resourceTreeData: Data(freshPodTreeJSON.utf8)
            ) {
                let monitorStart = ISO8601DateFormatter().date(from: "2026-12-24T09:00:00Z")!
                c.equal(
                    "发布后新建的 Pod 健康时部署完成",
                    snapshot.deploymentReadiness(targetName: "nova-api", notBefore: monitorStart),
                    .ready
                )
            } else {
                c.check("解析新 Pod 资源树", false)
            }

            let progressingPodJSON = """
            {
              "nodes": [
                {
                  "kind": "Pod",
                  "name": "nova-api-7d9c",
                  "namespace": "test",
                  "health": { "status": "Progressing" }
                }
              ]
            }
            """
            if let snapshot = ArgoCDApplicationSnapshot.parse(
                applicationData: Data(healthyApplicationJSON.utf8),
                resourceTreeData: Data(progressingPodJSON.utf8)
            ) {
                c.equal(
                    "目标容器仍在启动时等待",
                    snapshot.deploymentReadiness(targetName: "nova-api"),
                    .waiting(.targetNotHealthy("nova-api"))
                )
            } else {
                c.check("解析启动中的目标容器", false)
            }

            let failedOperationJSON = """
            {
              "metadata": { "name": "nova-api" },
              "status": {
                "sync": { "status": "Synced" },
                "health": { "status": "Healthy" },
                "operationState": { "phase": "Failed", "message": "Sync failed: manifest error" }
              }
            }
            """
            if let snapshot = ArgoCDApplicationSnapshot.parse(
                applicationData: Data(failedOperationJSON.utf8)
            ) {
                c.equal(
                    "Argo CD 同步失败返回失败原因",
                    snapshot.deploymentReadiness(targetName: ""),
                    .failed("Sync failed: manifest error")
                )
            } else {
                c.check("解析失败的 Argo CD 操作状态", false)
            }
        }

        await c.run("MergeReviewViewedStore") {
            let suite = "com.knot.selftest.reviewed.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suite) else {
                c.check("创建已查看测试 UserDefaults", false)
                return
            }
            defer { defaults.removePersistentDomain(forName: suite) }

            let original = makeFileDiff(text: "new line", lineNumber: 12)
            let path = MergeReviewViewedStore.reviewPath(for: original)
            c.equal("已查看路径取新文件路径", path, "Sources/App.swift")
            let scopeA = MergeReviewViewedStore.scopeKey(
                repositoryPath: "/tmp/Demo",
                sourceRef: "refs/heads/feature",
                targetRef: "refs/remotes/origin/main"
            )
            let scopeARelative = MergeReviewViewedStore.scopeKey(
                repositoryPath: "/tmp/Demo/",
                sourceRef: "refs/heads/feature",
                targetRef: "refs/remotes/origin/main"
            )
            let scopeB = MergeReviewViewedStore.scopeKey(
                repositoryPath: "/tmp/Demo",
                sourceRef: "refs/heads/feature",
                targetRef: "refs/remotes/origin/master"
            )
            c.equal("仓库路径规范化后 scope 一致", scopeA, scopeARelative)
            c.notEqual("不同对比分支 scope 隔离", scopeA, scopeB)

            let fingerprint = MergeReviewViewedStore.fingerprint(for: original)
            MergeReviewViewedStore.setReviewed(true, file: original, scopeKey: scopeA, defaults: defaults)
            c.equal(
                "标记已查看后无修改文件保持已查看",
                MergeReviewViewedStore.reviewedPaths(files: [original], scopeKey: scopeA, defaults: defaults),
                [path]
            )
            c.equal(
                "已查看状态按仓库/分支 scope 隔离",
                MergeReviewViewedStore.reviewedPaths(files: [original], scopeKey: scopeB, defaults: defaults),
                []
            )

            let changed = makeFileDiff(text: "changed new line", lineNumber: 12)
            c.notEqual("文件修改后指纹变化", MergeReviewViewedStore.fingerprint(for: changed), fingerprint)
            c.check(
                "文件再次修改后不再显示已查看",
                MergeReviewViewedStore.reviewedPaths(files: [changed], scopeKey: scopeA, defaults: defaults).isEmpty
            )

            let lineShifted = makeFileDiff(text: "new line", lineNumber: 13)
            c.check(
                "差异行号变化同样使已查看失效",
                MergeReviewViewedStore.reviewedPaths(files: [lineShifted], scopeKey: scopeA, defaults: defaults).isEmpty
            )

            MergeReviewViewedStore.setReviewed(false, file: original, scopeKey: scopeA, defaults: defaults)
            c.check(
                "取消已查看后记录清除",
                MergeReviewViewedStore.reviewedPaths(files: [original], scopeKey: scopeA, defaults: defaults).isEmpty
            )

            let renamed = FileDiff(
                oldPath: "Sources/Old.swift",
                newPath: "Sources/New.swift",
                kind: .text,
                hunks: []
            )
            c.equal("重命名文件路径取新路径", MergeReviewViewedStore.reviewPath(for: renamed), "Sources/New.swift")
            let deleted = FileDiff(
                oldPath: "Sources/Deleted.swift",
                newPath: "",
                kind: .text,
                hunks: []
            )
            c.equal("删除文件路径回退旧路径", MergeReviewViewedStore.reviewPath(for: deleted), "Sources/Deleted.swift")
        }

        await c.run("ReleaseProjectProfileArgoCDFields") {
            let legacyJSON = """
            {
              "branchPrefixes": "release/",
              "droneEnabled": false,
              "testBranch": "test"
            }
            """
            if let legacy = try? JSONDecoder().decode(ReleaseProjectProfile.self, from: Data(legacyJSON.utf8)) {
                c.equal("旧配置 Argo CD 默认关闭", legacy.argocdEnabled, false)
                c.equal("旧配置 Argo CD 地址默认为空", legacy.argocdServerURL, "")
                c.equal("旧配置 Argo CD 应用默认为空", legacy.argocdApplication, "")
                c.equal("旧配置 Argo CD 容器过滤默认为空", legacy.argocdTarget, "")
            } else {
                c.check("解码旧版发布配置", false)
            }

            let profile = ReleaseProjectProfile(
                argocdEnabled: true,
                argocdServerURL: "https://argo.example.com/argocd",
                argocdApplication: "nova-api",
                argocdTarget: "nova-api"
            )
            if let data = try? JSONEncoder().encode(profile),
               let decoded = try? JSONDecoder().decode(ReleaseProjectProfile.self, from: data) {
                c.equal("Argo CD 配置编码往返", decoded, profile)
                c.equal("Argo CD 地址保留子路径", decoded.argocdServerURL, "https://argo.example.com/argocd")
            } else {
                c.check("Argo CD 发布配置编码往返", false)
            }
        }
    }

    private static func makeFileDiff(text: String, lineNumber: Int) -> FileDiff {
        let line = DiffLine(
            kind: .addition,
            text: text,
            newLineNumber: lineNumber
        )
        let hunk = DiffHunk(
            header: "@@ -10,1 +10,2 @@",
            oldStart: 10,
            oldCount: 1,
            newStart: 10,
            newCount: 2,
            section: "",
            lines: [line]
        )
        return FileDiff(
            oldPath: "Sources/App.swift",
            newPath: "Sources/App.swift",
            kind: .text,
            hunks: [hunk]
        )
    }
}
