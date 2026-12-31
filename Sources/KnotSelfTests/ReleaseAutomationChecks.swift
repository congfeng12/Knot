import Foundation
import GitKit
import PlatformKit

/// 发布分支合并与版本号规则自检。
public enum ReleaseAutomationChecks {
    public static func run(_ c: Checker) async {
        await c.run("ReleaseProjectProfileStore") {
            let suite = "com.knot.selftest.release.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suite) else {
                c.check("创建隔离 UserDefaults", false)
                return
            }
            defer { defaults.removePersistentDomain(forName: suite) }

            let perfSSH = ReleaseProjectIdentity.resolve(
                remoteURL: "git@github.com:dingteam/dingteam-apps-perf.git",
                repositoryURL: URL(fileURLWithPath: "/tmp/dingteam-apps-perf"),
                preferredName: "perf"
            )
            let perfHTTPS = ReleaseProjectIdentity.resolve(
                remoteURL: "https://github.com/dingteam/dingteam-apps-perf.git",
                repositoryURL: URL(fileURLWithPath: "/tmp/another-checkout"),
                preferredName: "perf"
            )
            let mcp = ReleaseProjectIdentity.resolve(
                remoteURL: "git@github.com:dingteam/dingteam-common-mcp.git",
                repositoryURL: URL(fileURLWithPath: "/tmp/dingteam-common-mcp"),
                preferredName: "mcp"
            )
            c.equal("SSH 与 HTTPS Git 地址归一为同一项目", perfSSH.key, perfHTTPS.key)
            c.notEqual("perf 与 mcp 项目配置隔离", perfSSH.key, mcp.key)
            c.equal("项目名称取 Git 仓库名而非备注", perfSSH.displayName, "dingteam-apps-perf")
            c.equal("发布项目下拉标题只显示 Git 项目名", perfSSH.metadata.optionTitle, "dingteam-apps-perf")
            let legacyMetadata = ReleaseProjectMetadata(
                key: perfSSH.key,
                displayName: "我的备注组",
                remoteLabel: "github.com/dingteam/dingteam-apps-perf",
                repositoryPath: nil
            )
            c.equal("旧备注名不进入下拉标题", legacyMetadata.optionTitle, "dingteam-apps-perf")
            c.check("未登记项目默认无版本规则", ReleaseProjectProfileStore.profile(
                for: perfSSH,
                defaults: defaults
            ).workflowNodes.first(where: { $0.kind == .modifyVersion })?.versionRules.isEmpty == true)
            let defaultNodes = ReleaseProjectProfile().workflowNodes
            c.equal(
                "默认流程节点包含版本修改与当前项目合并请求",
                defaultNodes.map(\.kind),
                [.modifyVersion, .createPullRequest]
            )
            c.equal(
                "默认合并请求节点使用当前项目并支持分支占位符",
                defaultNodes.last?.sourceBranch,
                "{branch}"
            )
            c.equal("默认合并请求目标分支占位符", defaultNodes.last?.targetBranch, "{base}")
            c.check("Drone 地址无默认值需手动填写", ReleaseAutomationSettings.defaultDroneServerURL.isEmpty)
            c.equal("发布配置 Drone 地址默认留空", ReleaseProjectProfile().droneServerURL, "")

            let legacyJSON = """
            {
              "branchPrefixes": "release/",
              "updateVersionEnabled": true,
              "createPullRequestEnabled": true,
              "versionRules": [
                {
                  "id": "\(UUID().uuidString)",
                  "filePath": "pom.xml",
                  "kind": "regex",
                  "fieldOrPattern": "<version>([^<]+)</version>"
                }
              ]
            }
            """
            let legacyProfile = try JSONDecoder().decode(
                ReleaseProjectProfile.self,
                from: Data(legacyJSON.utf8)
            )
            c.equal(
                "旧版发布配置迁移为流程节点",
                legacyProfile.workflowNodes.map(\.kind),
                [.modifyVersion, .createPullRequest]
            )
            c.equal(
                "旧版发布配置迁移为单套发布配置",
                legacyProfile.releaseConfigurations.count,
                1
            )
            c.equal(
                "旧版发布配置保留分支前缀",
                legacyProfile.releaseConfigurations.first?.branchPrefixes,
                "release/"
            )
            c.equal(
                "旧版版本规则迁移到版本节点",
                legacyProfile.workflowNodes.first?.versionRules.first?.filePath,
                "pom.xml"
            )
            c.equal(
                "默认测试流程节点包含拉取、合并、推送测试分支",
                ReleaseProjectProfile().testWorkflowNodes.map(\.kind),
                [.pullTestBranch, .mergeSourceToTest, .pushTestBranch]
            )
            c.check("默认发布配置无命名 Drone 配置", ReleaseProjectProfile().droneConfigurations.isEmpty)
            c.check("默认发布配置无命名 Argo CD 配置", ReleaseProjectProfile().argoCDConfigurations.isEmpty)

            let legacyMonitorJSON = """
            {
              "branchPrefixes": "release/",
              "testBranch": "test",
              "droneEnabled": true,
              "droneServerURL": "https://drone.example.com",
              "droneRepository": "team/perf",
              "dronePromoteTarget": "test, staging",
              "argocdEnabled": true,
              "argocdServerURL": "https://argo.example.com",
              "argocdApplication": "perf-api",
              "argocdTarget": "perf-api"
            }
            """
            if let migrated = try? JSONDecoder().decode(
                ReleaseProjectProfile.self,
                from: Data(legacyMonitorJSON.utf8)
            ) {
                c.equal("旧版 Drone 配置迁移为单个命名配置", migrated.droneConfigurations.count, 1)
                c.equal(
                    "旧版 Drone 配置使用兼容 ID",
                    migrated.droneConfigurations.first?.id,
                    ReleaseDroneConfiguration.legacyID
                )
                c.equal(
                    "旧版 Drone 配置保留名称与地址",
                    migrated.droneConfigurations.first?.serverURL,
                    "https://drone.example.com"
                )
                c.equal(
                    "旧版 Drone 多 Promote 目标迁移到配置",
                    migrated.droneConfigurations.first?.normalizedPromoteTargets,
                    ["test", "staging"]
                )
                c.equal("旧版 Argo CD 配置迁移为单个命名配置", migrated.argoCDConfigurations.count, 1)
                c.equal(
                    "旧版 Argo CD 配置保留应用",
                    migrated.argoCDConfigurations.first?.application,
                    "perf-api"
                )
                c.equal(
                    "旧版启用的 Drone/Argo 步骤迁移为流程节点",
                    migrated.testWorkflowNodes.map(\.kind),
                    [
                        .pullTestBranch,
                        .mergeSourceToTest,
                        .pushTestBranch,
                        .droneBuild,
                        .dronePromote,
                        .argocdDeploy,
                    ]
                )
                c.equal(
                    "迁移的 Drone 节点引用迁移后的配置",
                    migrated.testWorkflowNodes.first { $0.kind == .droneBuild }?.integrationID,
                    migrated.droneConfigurations.first?.id
                )
                c.equal(
                    "迁移的 Argo CD 节点引用迁移后的配置",
                    migrated.testWorkflowNodes.first { $0.kind == .argocdDeploy }?.integrationID,
                    migrated.argoCDConfigurations.first?.id
                )
            } else {
                c.check("解码旧版监控配置", false)
            }

            let droneTest = ReleaseDroneConfiguration(
                name: "测试 Drone",
                serverURL: "https://drone-test.example.com",
                repository: "team/test",
                promoteTargets: ["test", "test", "staging"]
            )
            let droneProd = ReleaseDroneConfiguration(
                name: "生产 Drone",
                serverURL: "https://drone-prod.example.com",
                repository: "team/prod",
                promoteTargets: ["prod"]
            )
            let argoTest = ReleaseArgoCDConfiguration(
                name: "测试 Argo CD",
                serverURL: "https://argo-test.example.com",
                application: "perf-test",
                target: "api"
            )
            let argoProd = ReleaseArgoCDConfiguration(
                name: "生产 Argo CD",
                serverURL: "https://argo-prod.example.com",
                application: "perf-prod",
                target: "api"
            )
            c.equal(
                "Drone 配置 Promote 目标自动去重并忽略空项",
                droneTest.normalizedPromoteTargets,
                ["test", "staging"]
            )
            let namedProfile = ReleaseProjectProfile(
                workflowNodes: [
                    .modifyVersion(),
                    .waitVersionTagBuild(droneConfigID: droneProd.id, tagTemplate: "v{version}"),
                    .createPullRequest(),
                ],
                droneConfigurations: [droneTest, droneProd],
                argoCDConfigurations: [argoTest, argoProd],
                testWorkflowNodes: [
                    .pullTestBranch(),
                    .mergeSourceToTest(),
                    .pushTestBranch(),
                    .droneBuild(droneConfigID: droneTest.id),
                    .dronePromote(droneConfigID: droneTest.id, promoteTarget: "staging"),
                    .argocdDeploy(argoCDConfigID: argoTest.id),
                    .argocdDeploy(argoCDConfigID: argoProd.id),
                ]
            )
            if let data = try? JSONEncoder().encode(namedProfile),
               let decoded = try? JSONDecoder().decode(ReleaseProjectProfile.self, from: data) {
                c.equal("命名监控配置与测试流程节点编码往返", decoded, namedProfile)
                c.equal(
                    "等待版本标签构建节点保留 Drone 配置与标签模板",
                    decoded.workflowNodes.first { $0.kind == .waitVersionTagBuild }?.tagTemplate,
                    "v{version}"
                )
                c.equal(
                    "Drone Promote 节点保留指定目标",
                    decoded.testWorkflowNodes.first { $0.kind == .dronePromote }?.promoteTarget,
                    "staging"
                )
                c.equal(
                    "同一测试流程可引用多个 Argo CD 配置",
                    decoded.testWorkflowNodes.filter { $0.kind == .argocdDeploy }.compactMap(\.integrationID),
                    [argoTest.id, argoProd.id]
                )
            } else {
                c.check("命名监控配置与测试流程节点编码往返", false)
            }

            c.equal(
                "发布流程节点上限为 10",
                ReleaseAutomationSettings.maximumWorkflowNodes,
                10
            )
            let cappedProfile = ReleaseProjectProfile(
                workflowNodes: (0..<12).map { _ in .createPullRequest() }
            )
            c.equal("创建发布配置时截断超出上限的节点", cappedProfile.workflowNodes.count, 10)

            var perfProfile = ReleaseProjectProfile()
            perfProfile.branchPrefixes = "release/, hotfix/"
            perfProfile.testBranch = "test-env"
            perfProfile.droneEnabled = true
            perfProfile.droneServerURL = "https://drone.example.com"
            perfProfile.droneRepository = "perf/dingteam-apps-perf"
            perfProfile.dronePromoteTarget = "prod"
            perfProfile.workflowNodes = [
                .modifyVersion(versionRules: [
                    ReleaseVersionFileRule(
                        filePath: "pom.xml",
                        kind: .regex,
                        fieldOrPattern: "<version>([^<]+)</version>"
                    )
                ]),
                .createPullRequest(
                    targetProjectKey: "",
                    sourceBranch: "{branch}",
                    targetBranch: "{base}"
                )
            ]
            ReleaseProjectProfileStore.save(perfProfile, for: perfSSH, defaults: defaults)

            var mcpProfile = ReleaseProjectProfile()
            mcpProfile.workflowNodes = [
                .modifyVersion(versionRules: [
                    ReleaseVersionFileRule(
                        filePath: "package.json",
                        kind: .json,
                        fieldOrPattern: "version"
                    )
                ])
            ]
            ReleaseProjectProfileStore.save(mcpProfile, for: mcp, defaults: defaults)

            c.equal(
                "perf 项目配置独立持久化",
                ReleaseProjectProfileStore.profile(for: perfHTTPS, defaults: defaults),
                perfProfile
            )
            c.equal(
                "单个 Promote 目标解析",
                ReleaseProjectProfile().dronePromoteTargets,
                ["test"]
            )
            var multiTargetProfile = perfProfile
            multiTargetProfile.dronePromoteTarget = "test, staging，test\nprod"
            c.equal(
                "多个 Promote 目标按逗号/分号/换行解析并去重",
                multiTargetProfile.dronePromoteTargets,
                ["test", "staging", "prod"]
            )
            c.check(
                "空白 Promote 目标配置解析为空列表",
                ReleaseProjectProfile(dronePromoteTarget: "  , ; ").dronePromoteTargets.isEmpty
            )
            ReleaseProjectProfileStore.save(multiTargetProfile, for: perfSSH, defaults: defaults)
            c.equal(
                "多个 Promote 目标随项目配置持久化",
                ReleaseProjectProfileStore.profile(for: perfHTTPS, defaults: defaults).dronePromoteTargets,
                ["test", "staging", "prod"]
            )

            let configurations = [
                ReleaseConfiguration(
                    name: "标准发布",
                    branchPrefixes: "release/",
                    workflowNodes: [.modifyVersion()]
                ),
                ReleaseConfiguration(
                    name: "热修复",
                    branchPrefixes: "hotfix/, patch/",
                    baseBranch: "main",
                    workflowNodes: [.createPullRequest()]
                ),
            ]
            let multiConfigProfile = ReleaseProjectProfile(
                releaseConfigurations: configurations,
                testBranch: "test-env",
                droneEnabled: true,
                droneServerURL: "https://drone.example.com",
                droneRepository: "perf/dingteam-apps-perf",
                dronePromoteTarget: "test, staging"
            )
            c.equal(
                "多套发布配置保留顺序与ID",
                multiConfigProfile.releaseConfigurations,
                configurations
            )
            c.equal(
                "兼容字段映射到首个发布配置",
                multiConfigProfile.branchPrefixes,
                "release/"
            )
            let encodedProfile = try JSONEncoder().encode(multiConfigProfile)
            let decodedProfile = try JSONDecoder().decode(
                ReleaseProjectProfile.self,
                from: encodedProfile
            )
            c.equal("多套发布配置编码往返", decodedProfile, multiConfigProfile)
            let encodedObject = try JSONSerialization.jsonObject(with: encodedProfile) as? [String: Any]
            c.equal(
                "编码同时保留旧版首套分支前缀字段",
                encodedObject?["branchPrefixes"] as? String,
                "release/"
            )
            c.equal(
                "编码同时保留旧版首套流程节点",
                (encodedObject?["workflowNodes"] as? [Any])?.count,
                1
            )
            ReleaseProjectProfileStore.save(multiConfigProfile, for: perfSSH, defaults: defaults)
            c.equal(
                "多套发布配置按项目持久化",
                ReleaseProjectProfileStore.profile(for: perfHTTPS, defaults: defaults).releaseConfigurations,
                configurations
            )
            c.equal(
                "mcp 项目配置独立持久化",
                ReleaseProjectProfileStore.profile(for: mcp, defaults: defaults),
                mcpProfile
            )
            let projects = ReleaseProjectProfileStore.allProjects(defaults: defaults)
            c.equal(
                "持久化项目列表包含 perf 与 mcp",
                Set(projects.map(\.key)),
                Set([perfSSH.key, mcp.key])
            )
            ReleaseProjectProfileStore.removeProject(key: mcp.key, defaults: defaults)
            c.check(
                "删除项目配置后不再出现在列表",
                !ReleaseProjectProfileStore.allProjects(defaults: defaults)
                    .contains { $0.key == mcp.key }
            )
        }

        await c.run("ReleaseProductionWorkflowPlan") {
            let version = ReleaseWorkflowNode.modifyVersion()
            let wait = ReleaseWorkflowNode.waitVersionTagBuild(droneConfigID: UUID())
            let pullRequest = ReleaseWorkflowNode.createPullRequest()
            let gitops = ReleaseWorkflowNode.createPullRequest(
                targetProjectKey: "remote:git-inc.dingteam.com/ops/dingteam-gitops",
                sourceBranch: "dev",
                targetBranch: "release/perf"
            )
            let rawNodes = [pullRequest, wait, version, gitops]

            let normalized = ReleaseAutomationSettings.normalizedProductionWorkflowNodes(rawNodes)
            c.equal(
                "生产发布节点顺序固定为版本号在前、合并请求与标签构建保留原顺序",
                normalized.map(\.id),
                [version.id, pullRequest.id, wait.id, gitops.id]
            )

            let plan = ReleaseAutomationSettings.productionWorkflowSteps(for: rawNodes)
            let descriptors: [String] = plan.map { item in
                switch item {
                case .mergeSourceBranch: return "merge"
                case .pushReleaseBranch: return "push"
                case .node(let node):
                    switch node.kind {
                    case .modifyVersion: return "version"
                    case .createPullRequest: return "pullRequest"
                    case .waitVersionTagBuild: return "waitTagBuild"
                    default: return "other"
                    }
                }
            }
            c.equal(
                "生产发布完整计划包含固定合并与推送步骤且与实际执行一致",
                descriptors,
                ["merge", "version", "push", "pullRequest", "waitTagBuild", "pullRequest"]
            )

            let suite = "com.knot.selftest.release.plan.\(UUID().uuidString)"
            if let defaults = UserDefaults(suiteName: suite) {
                defer { defaults.removePersistentDomain(forName: suite) }
                let identity = ReleaseProjectIdentity.resolve(
                    remoteURL: "git@github.com:dingteam/dingteam-apps-perf.git",
                    repositoryURL: URL(fileURLWithPath: "/tmp/dingteam-apps-perf"),
                    preferredName: "perf"
                )
                var profile = ReleaseProjectProfile()
                profile.releaseConfigurations[0].workflowNodes = rawNodes
                ReleaseProjectProfileStore.save(profile, for: identity, defaults: defaults)
                let loaded = ReleaseProjectProfileStore.profile(for: identity, defaults: defaults)
                c.equal(
                    "读取旧配置时自动规范化生产发布节点顺序",
                    loaded.workflowNodes.map(\.id),
                    [version.id, pullRequest.id, wait.id, gitops.id]
                )
            } else {
                c.check("创建生产流程迁移测试 UserDefaults", false)
            }
        }

        await c.run("ReleaseVersionFileRule format inference") {
            c.equal(
                "JSON 扩展名自动识别",
                ReleaseVersionFileRule.inferredKind(forPath: "package.json"),
                .json
            )
            c.equal(
                "YAML 扩展名自动识别",
                ReleaseVersionFileRule.inferredKind(forPath: "values.yaml"),
                .yaml
            )
            c.equal(
                "Plist 扩展名自动识别",
                ReleaseVersionFileRule.inferredKind(forPath: "Resources/Info.plist"),
                .plist
            )
            c.equal(
                "其他扩展名回退正则",
                ReleaseVersionFileRule.inferredKind(forPath: "pom.xml"),
                .regex
            )
            c.equal(
                "默认字段按格式推断",
                ReleaseVersionFileRule.defaultField(for: .plist),
                "CFBundleShortVersionString"
            )
        }

        await c.run("ReleaseVersionFileRule metadata") {
            let legacyJSON = """
            {"id":"\(UUID().uuidString)","filePath":"package.json","kind":"json","fieldOrPattern":"version"}
            """
            let legacyRule = try? JSONDecoder().decode(
                ReleaseVersionFileRule.self,
                from: Data(legacyJSON.utf8)
            )
            c.equal("旧版版本规则缺少名称时默认为空", legacyRule?.displayName, "")

            let namedRule = ReleaseVersionFileRule(
                filePath: "/Users/demo/work/dingteam-apps-perf/pom.xml",
                kind: .regex,
                fieldOrPattern: "<version>([^<]+)</version>",
                displayName: "主版本"
            )
            let encoded = try? JSONEncoder().encode(namedRule)
            let decoded = encoded.flatMap {
                try? JSONDecoder().decode(ReleaseVersionFileRule.self, from: $0)
            }
            c.equal("版本文件规则名称编码往返", decoded?.displayName, "主版本")
            c.equal(
                "绝对路径仅展示末尾三段",
                ReleaseVersionFileRule.compactPath(
                    "/Users/demo/work/dingteam-apps-perf/dingteam-apps-perf-start/pom.xml"
                ),
                "…/dingteam-apps-perf/dingteam-apps-perf-start/pom.xml"
            )
            c.equal(
                "浅层相对路径保持紧凑显示",
                ReleaseVersionFileRule.compactPath("Resources/Info.plist"),
                "Resources/Info.plist"
            )
            c.equal(
                "自定义名称优先作为配置标题",
                namedRule.displayTitle,
                "主版本"
            )
            c.equal(
                "未命名规则标题显示路径尾部",
                ReleaseVersionFileRule(
                    filePath: "/a/b/c/d/package.json",
                    kind: .json,
                    fieldOrPattern: "version"
                ).displayTitle,
                "…/c/d/package.json"
            )

            let jsonRule = ReleaseVersionFileRule(
                filePath: "package.json",
                kind: .json,
                fieldOrPattern: "version"
            )
            let jsonText = "{\"name\":\"demo\",\"version\":\"1.2.3\"}"
            c.equal(
                "读取 JSON 当前版本号",
                try jsonRule.readingVersion(from: jsonText),
                "1.2.3"
            )
            let mavenText = """
            <project>
              <parent>
                <artifactId>dingteam-apps-parent</artifactId>
                <version>0.0.8.6</version>
              </parent>
              <artifactId>dingteam-apps-perf</artifactId>
              <version>7.96.7</version>
            </project>
            """
            if let detected = ReleaseVersionFileRule.detectedConfiguration(
                filePath: "pom.xml",
                content: mavenText
            ) {
                c.equal("Maven 自动识别为正则规则", detected.kind, .regex)
                let mavenRule = ReleaseVersionFileRule(
                    filePath: "pom.xml",
                    kind: detected.kind,
                    fieldOrPattern: detected.fieldOrPattern
                )
                c.equal(
                    "Maven 自动规则读取项目版本而非 parent 版本",
                    try mavenRule.readingVersion(from: mavenText),
                    "7.96.7"
                )
                let updated = try mavenRule.applying(to: mavenText, version: "7.97.0")
                c.check("Maven 自动规则替换项目版本", updated.contains("<version>7.97.0</version>"))
                c.check("Maven 自动规则不替换 parent 版本", updated.contains("<version>0.0.8.6</version>"))
            } else {
                c.check("Maven 自动识别版本规则", false)
            }
            if let detected = ReleaseVersionFileRule.detectedConfiguration(
                filePath: "package.json",
                content: "{\"name\":\"demo\",\"version\":\"1.2.3\"}"
            ) {
                c.equal("JSON 自动识别版本字段", detected.kind, .json)
                c.equal("JSON 自动识别字段名", detected.fieldOrPattern, "version")
            } else {
                c.check("JSON 自动识别版本规则", false)
            }
            if let detected = ReleaseVersionFileRule.detectedConfiguration(
                filePath: "Info.plist",
                content: "<key>CFBundleShortVersionString</key><string>1.0.0</string>"
            ) {
                c.equal("Plist 自动识别版本字段", detected.kind, .plist)
                c.equal("Plist 自动识别字段名", detected.fieldOrPattern, "CFBundleShortVersionString")
            } else {
                c.check("Plist 自动识别版本规则", false)
            }
            let kustomizationText = """
            apiVersion: kustomize.config.k8s.io/v1beta1
            kind: Kustomization
            images:
              - name: registry-vpc.cn-hangzhou.aliyuncs.com/dingteam/dingteam-apps-perf-start
                newTag: 7.97.0
            #    newTag: 7.48.5
            """
            if let detected = ReleaseVersionFileRule.detectedConfiguration(
                filePath: "kustomization.yaml",
                content: kustomizationText
            ) {
                c.equal("Kustomize 自动识别为 YAML 字段规则", detected.kind, .yaml)
                c.equal("Kustomize 自动识别 newTag 字段", detected.fieldOrPattern, "newTag")
                let rule = ReleaseVersionFileRule(
                    filePath: "kustomization.yaml",
                    kind: detected.kind,
                    fieldOrPattern: detected.fieldOrPattern
                )
                c.equal(
                    "Kustomize 自动规则读取当前镜像版本",
                    try rule.readingVersion(from: kustomizationText),
                    "7.97.0"
                )
                let updated = try rule.applying(to: kustomizationText, version: "7.98.0")
                c.check("Kustomize 自动规则替换 newTag", updated.contains("newTag: 7.98.0"))
                c.check("Kustomize 自动规则不替换注释版本", updated.contains("#    newTag: 7.48.5"))
            } else {
                c.check("Kustomize 自动识别版本规则", false)
            }
            if let detected = ReleaseVersionFileRule.detectedConfiguration(
                filePath: "gradle.properties",
                content: "version=2.4.6\nname=demo"
            ) {
                c.equal("Properties 自动识别为正则规则", detected.kind, .regex)
                let rule = ReleaseVersionFileRule(
                    filePath: "gradle.properties",
                    kind: detected.kind,
                    fieldOrPattern: detected.fieldOrPattern
                )
                c.equal("Properties 自动正则可读取版本", try rule.readingVersion(from: "version=2.4.6\nname=demo"), "2.4.6")
            } else {
                c.check("Properties 自动识别版本规则", false)
            }
        }

        await c.run("ReleaseVersionFileRule") {
            let json = """
            {
              "name": "demo",
              "version": "1.0.0"
            }
            """
            let jsonRule = ReleaseVersionFileRule(
                filePath: "package.json",
                kind: .json,
                fieldOrPattern: "version"
            )
            let updatedJSON = try jsonRule.applying(to: json, version: "1.2.3")
            c.check("JSON 版本号被替换", updatedJSON.contains("\"version\": \"1.2.3\""))
            c.check("JSON 其他字段保持不变", updatedJSON.contains("\"name\": \"demo\""))

            let plist = """
            <plist version="1.0">
            <dict>
              <key>CFBundleShortVersionString</key>
              <string>1.0.0</string>
              <key>CFBundleVersion</key>
              <string>10</string>
            </dict>
            </plist>
            """
            let plistRule = ReleaseVersionFileRule(
                filePath: "Info.plist",
                kind: .plist,
                fieldOrPattern: "CFBundleShortVersionString"
            )
            let updatedPlist = try plistRule.applying(to: plist, version: "1.2.3")
            c.check("Plist 版本号被替换", updatedPlist.contains("<string>1.2.3</string>"))
            c.check("Plist 构建号保持不变", updatedPlist.contains("<string>10</string>"))

            let yamlRule = ReleaseVersionFileRule(
                filePath: "chart.yaml",
                kind: .yaml,
                fieldOrPattern: "version"
            )
            let updatedYAML = try yamlRule.applying(
                to: "name: demo\nversion: \"1.0.0\" # build\napp:\n  version: 0.9.0\n",
                version: "1.2.3"
            )
            c.check("YAML 顶层字段版本号被替换", updatedYAML.contains("version: \"1.2.3\" # build"))
            c.check("YAML 保留其他字段", updatedYAML.contains("name: demo"))
            c.check("YAML 嵌套同名字段不被误改", updatedYAML.contains("  version: 0.9.0"))

            let regexRule = ReleaseVersionFileRule(
                filePath: "version.txt",
                kind: .regex,
                fieldOrPattern: #"version\s*=\s*"([^"]+)""#
            )
            let updatedText = try regexRule.applying(to: "version = \"1.0.0\"\n", version: "2.0.0")
            c.equal("正则捕获组被替换", updatedText, "version = \"2.0.0\"\n")

            let jsonText = "{\n  \"name\": \"demo\",\n  \"version\": \"1.0.0\"\n}\n"
            let jsonNS = jsonText as NSString
            let selectedRange = jsonNS.range(of: "1.0.0")
            let generatedJSONPattern = try VersionRulePatternGenerator.pattern(
                in: jsonText,
                selectedRange: selectedRange
            )
            let generatedJSONRule = ReleaseVersionFileRule(
                filePath: "package.json",
                kind: .regex,
                fieldOrPattern: generatedJSONPattern
            )
            let updatedJSONByPattern = try generatedJSONRule.applying(
                to: jsonText,
                version: "2.4.6"
            )
            c.check("框选 JSON 版本号生成正则可替换版本", updatedJSONByPattern.contains("\"version\": \"2.4.6\""))
            c.check("框选 JSON 正则不影响其他字段", updatedJSONByPattern.contains("\"name\": \"demo\""))

            let plistText = """
            <plist version="1.0">
            <dict>
              <key>CFBundleVersion</key>
              <string>1</string>
              <key>CFBundleShortVersionString</key>
              <string>1.0.0</string>
            </dict>
            </plist>
            """
            let plistNS = plistText as NSString
            let plistSelection = plistNS.range(of: "1.0.0")
            let generatedPlistPattern = try VersionRulePatternGenerator.pattern(
                in: plistText,
                selectedRange: plistSelection
            )
            let generatedPlistRule = ReleaseVersionFileRule(
                filePath: "Info.plist",
                kind: .regex,
                fieldOrPattern: generatedPlistPattern
            )
            let updatedPlistByPattern = try generatedPlistRule.applying(
                to: plistText,
                version: "3.0.0"
            )
            c.check("框选 Plist 版本号生成唯一上下文正则", updatedPlistByPattern.contains("<string>3.0.0</string>"))
            c.check("框选 Plist 正则不误改构建号", updatedPlistByPattern.contains("<string>1</string>"))

            let yamlText = "name: demo\nversion: 1.0.0\n"
            let yamlNS = yamlText as NSString
            let yamlSelection = yamlNS.range(of: "1.0.0")
            let generatedYAMLPattern = try VersionRulePatternGenerator.pattern(
                in: yamlText,
                selectedRange: yamlSelection
            )
            let generatedYAMLRule = ReleaseVersionFileRule(
                filePath: "values.yaml",
                kind: .regex,
                fieldOrPattern: generatedYAMLPattern
            )
            let updatedYAMLByPattern = try generatedYAMLRule.applying(
                to: yamlText,
                version: "9.9.9"
            )
            c.check("框选 YAML 版本号生成正则可替换版本", updatedYAMLByPattern.contains("version: 9.9.9"))

            let kustomizationText = """
            images:
              - name: registry-vpc.cn-hangzhou.aliyuncs.com/dingteam/dingteam-apps-perf-start
                newTag: 7.96.5
              - name: registry-vpc.cn-hangzhou.aliyuncs.com/dingteam/dingteam-apps-perf-start-gray
                newTag: 7.96.5-tmp
            """
            let kustomizationNS = kustomizationText as NSString
            let tmpTagRange = kustomizationNS.range(of: "7.96.5-tmp")
            let generatedKustomizationPattern = try VersionRulePatternGenerator.pattern(
                in: kustomizationText,
                selectedRange: NSRange(location: tmpTagRange.location, length: (("7.96.5") as NSString).length)
            )
            c.check(
                "框选带缩进版本号保留行首空格",
                generatedKustomizationPattern.hasPrefix("    newTag: ")
            )
            let generatedKustomizationRule = ReleaseVersionFileRule(
                filePath: "kustomization.yaml",
                kind: .regex,
                fieldOrPattern: generatedKustomizationPattern
            )
            let updatedKustomizationByPattern = try generatedKustomizationRule.applying(
                to: kustomizationText,
                version: "7.97.0"
            )
            c.check(
                "框选带缩进版本号正则命中且保留 -tmp 后缀",
                updatedKustomizationByPattern.contains("    newTag: 7.97.0-tmp")
            )
            c.check(
                "框选带缩进版本号正则不误改普通 newTag",
                updatedKustomizationByPattern.contains("    newTag: 7.96.5\n")
            )
            let restoredRange = VersionRulePatternGenerator.captureRange(
                of: generatedKustomizationPattern,
                in: kustomizationText
            )
            c.equal(
                "已保存正则可定位并恢复上次框选范围",
                restoredRange.map { kustomizationNS.substring(with: $0) },
                "7.96.5"
            )
            c.check(
                "恢复范围定位到 -tmp 行而非普通 newTag",
                restoredRange?.location == tmpTagRange.location
            )
            c.check(
                "无法匹配的正则不恢复选区",
                VersionRulePatternGenerator.captureRange(
                    of: "not-present-([0-9]+)",
                    in: kustomizationText
                ) == nil
            )
            c.check(
                "缺少捕获组的已保存正则不恢复选区",
                VersionRulePatternGenerator.captureRange(
                    of: "    newTag: 7.96.5",
                    in: kustomizationText
                ) == nil
            )

            await c.expectThrows("缺失字段抛错") {
                _ = try jsonRule.applying(to: "{\"name\": \"demo\"}", version: "1.2.3")
            }
        }

        await c.run("GitWrite mergeIntoReleaseBranch") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            let repo = try await fixture.repository()

            try fixture.write(
                "package.json",
                "{\n  \"name\": \"demo\",\n  \"version\": \"1.0.0\"\n}\n"
            )
            try fixture.write(
                "Resources/Info.plist",
                """
                <plist version="1.0">
                <dict>
                  <key>CFBundleShortVersionString</key>
                  <string>1.0.0</string>
                </dict>
                </plist>
                """
            )
            try fixture.write("feature.txt", "base\n")
            try await fixture.commitAll("base")
            let baseMain = try await output(fixture, ["rev-parse", "main"])

            _ = try await fixture.gitChecked(["switch", "-c", "feature"])
            try fixture.write("feature.txt", "feature one\n")
            try await fixture.commitAll("feature one")

            _ = try await fixture.gitChecked(["switch", "main"])
            try fixture.write("main.txt", "main work\n")
            try await fixture.commitAll("main work")
            let mainAfterWork = try await output(fixture, ["rev-parse", "main"])

            let rules = [
                ReleaseVersionFileRule(
                    filePath: "package.json",
                    kind: .json,
                    fieldOrPattern: "version"
                ),
                ReleaseVersionFileRule(
                    filePath: "Resources/Info.plist",
                    kind: .plist,
                    fieldOrPattern: "CFBundleShortVersionString"
                ),
            ]
            let result = try await repo.mergeIntoReleaseBranch(
                source: "feature",
                releaseBranch: "release/1.1.0",
                baseBranch: "main",
                version: "1.1.0",
                versionRules: rules,
                commitMessage: "chore(release): 1.1.0"
            )
            c.check("创建发布分支", result.createdBranch)
            c.equal("发布分支名", result.releaseBranch, "release/1.1.0")
            c.equal(
                "更新文件列表",
                Set(result.updatedFiles),
                Set(["package.json", "Resources/Info.plist"])
            )
            let mainAfter = try await output(fixture, ["rev-parse", "main"])
            c.equal("发布操作不修改当前主分支", mainAfter, mainAfterWork)
            let current = try await output(fixture, ["symbolic-ref", "--short", "HEAD"])
            c.equal("发布操作不切换当前分支", current, "main")
            let status = try await output(fixture, ["status", "--porcelain"])
            c.check("发布操作不污染当前工作区", status.isEmpty)
            let packageAtRelease = try await output(
                fixture,
                ["show", "release/1.1.0:package.json"]
            )
            c.check("发布分支版本号已更新", packageAtRelease.contains("\"version\": \"1.1.0\""))
            let plistAtRelease = try await output(
                fixture,
                ["show", "release/1.1.0:Resources/Info.plist"]
            )
            c.check("发布分支 Plist 版本号已更新", plistAtRelease.contains("<string>1.1.0</string>"))
            let subject = try await output(
                fixture,
                ["log", "-1", "--format=%s", "release/1.1.0"]
            )
            c.equal("发布提交说明", subject, "chore(release): 1.1.0")
            let containsFeature = try await fixture.git([
                "merge-base", "--is-ancestor", "feature", "release/1.1.0"
            ])
            c.equal("发布分支包含来源分支", containsFeature.exitCode, 0)
            let containsMain = try await fixture.git([
                "merge-base", "--is-ancestor", "main", "release/1.1.0"
            ])
            c.equal("发布分支基于基线分支", containsMain.exitCode, 0)

            // 再次合并到已有发布分支（不修改版本）应保留已有提交并复用分支。
            _ = try await fixture.gitChecked(["switch", "feature"])
            try fixture.write("feature2.txt", "feature two\n")
            try await fixture.commitAll("feature two")
            _ = try await fixture.gitChecked(["switch", "main"])
            let updateResult = try await repo.mergeIntoReleaseBranch(
                source: "feature",
                releaseBranch: "release/1.1.0",
                baseBranch: "main"
            )
            c.check("已有发布分支不重复创建", !updateResult.createdBranch)
            let containsFeature2 = try await fixture.git([
                "merge-base", "--is-ancestor", "feature", "release/1.1.0"
            ])
            c.equal("已有发布分支追加上游提交", containsFeature2.exitCode, 0)
            let mainStill = try await output(fixture, ["rev-parse", "main"])
            c.equal("追加发布不修改主分支", mainStill, mainAfterWork)

            // 版本号规则失败时，已有发布分支必须保持不变。
            let releaseBeforeFailure = try await output(
                fixture,
                ["rev-parse", "release/1.1.0"]
            )
            await c.expectThrows("版本号字段缺失导致失败") {
                _ = try await repo.mergeIntoReleaseBranch(
                    source: "feature",
                    releaseBranch: "release/1.1.0",
                    baseBranch: "main",
                    version: "9.9.9",
                    versionRules: [
                        ReleaseVersionFileRule(
                            filePath: "package.json",
                            kind: .json,
                            fieldOrPattern: "missingVersionField"
                        )
                    ]
                )
            }
            let releaseAfterFailure = try await output(
                fixture,
                ["rev-parse", "release/1.1.0"]
            )
            c.equal("版本号失败不移动发布分支", releaseAfterFailure, releaseBeforeFailure)

            // 选择远端跟踪分支作为起点创建本地发布分支。
            _ = try await fixture.gitChecked([
                "update-ref", "refs/remotes/origin/release/2.0", baseMain
            ])
            let remoteStartResult = try await repo.mergeIntoReleaseBranch(
                source: "feature",
                releaseBranch: "release/2.0",
                baseBranch: "main",
                startPoint: "refs/remotes/origin/release/2.0"
            )
            c.check("远端分支起点创建本地发布分支", remoteStartResult.createdBranch)
            let containsRemoteBase = try await fixture.git([
                "merge-base", "--is-ancestor", baseMain, "release/2.0"
            ])
            c.equal("远端起点祖先保留", containsRemoteBase.exitCode, 0)

            // 绝对路径指向仓库内文件时映射到临时 worktree 修改，不触碰原工作区。
            let absoluteInRepo = fixture.url.appendingPathComponent("package.json").path
            let absoluteResult = try await repo.mergeIntoReleaseBranch(
                source: "feature",
                releaseBranch: "release/4.0.0",
                baseBranch: "main",
                version: "4.0.0",
                versionRules: [
                    ReleaseVersionFileRule(
                        filePath: absoluteInRepo,
                        kind: .json,
                        fieldOrPattern: "version"
                    )
                ]
            )
            c.check("仓库内绝对路径创建发布分支", absoluteResult.createdBranch)
            let release400Package = try await output(
                fixture,
                ["show", "release/4.0.0:package.json"]
            )
            c.check("仓库内绝对路径修改发布分支文件", release400Package.contains("\"version\": \"4.0.0\""))
            c.check("仓库内绝对路径不污染原工作区文件", try fixture.read("package.json").contains("\"version\": \"1.0.0\""))

            // 外部绝对路径（其他项目文件）按规则修改并在失败时回滚。
            let externalURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-release-version-\(UUID().uuidString).txt")
            defer { try? FileManager.default.removeItem(at: externalURL) }
            try "version = \"1.0.0\"\n".write(to: externalURL, atomically: true, encoding: .utf8)
            let externalRule = ReleaseVersionFileRule(
                filePath: externalURL.path,
                kind: .regex,
                fieldOrPattern: #"version\s*=\s*"([^"]+)""#
            )
            let externalResult = try await repo.mergeIntoReleaseBranch(
                source: "feature",
                releaseBranch: "release/5.0.0",
                baseBranch: "main",
                version: "5.0.0",
                versionRules: [externalRule]
            )
            c.check("外部绝对路径规则被记录", externalResult.updatedFiles.contains(externalURL.path))
            c.equal(
                "其他项目绝对路径文件版本已修改",
                try String(contentsOf: externalURL, encoding: .utf8),
                "version = \"5.0.0\"\n"
            )

            let externalBeforeFailure = try String(contentsOf: externalURL, encoding: .utf8)
            await c.expectThrows("外部文件与仓库规则混合失败回滚") {
                _ = try await repo.mergeIntoReleaseBranch(
                    source: "feature",
                    releaseBranch: "release/5.0.0",
                    baseBranch: "main",
                    version: "6.0.0",
                    versionRules: [
                        ReleaseVersionFileRule(
                            filePath: externalURL.path,
                            kind: .regex,
                            fieldOrPattern: #"version\s*=\s*"([^"]+)""#
                        ),
                        ReleaseVersionFileRule(
                            filePath: "package.json",
                            kind: .json,
                            fieldOrPattern: "missingVersionField"
                        ),
                    ]
                )
            }
            c.equal(
                "失败时外部文件保持原值",
                try String(contentsOf: externalURL, encoding: .utf8),
                externalBeforeFailure
            )

            // 其他本地项目（独立 Git 仓库）的版本文件需要提交并推送。
            let externalProject = try await GitFixture.make()
            defer { externalProject.destroy() }
            let bareRemote = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-release-remote-\(UUID().uuidString).git")
            defer { try? FileManager.default.removeItem(at: bareRemote) }
            let bareInit = try await externalProject.executor.run(
                ["init", "--bare", bareRemote.path],
                in: FileManager.default.temporaryDirectory
            )
            c.equal("创建外部项目裸远端", bareInit.exitCode, 0)
            try externalProject.write("version.txt", "version = \"1.0.0\"\n")
            try await externalProject.commitAll("external base")
            try await externalProject.gitChecked(["remote", "add", "origin", bareRemote.path])
            try await externalProject.gitChecked(["push", "-u", "origin", "main"])
            let externalGitFile = externalProject.url.appendingPathComponent("version.txt").path
            let externalGitResult = try await repo.mergeIntoReleaseBranch(
                source: "feature",
                releaseBranch: "release/6.0.0",
                baseBranch: "main",
                version: "6.0.0",
                versionRules: [
                    ReleaseVersionFileRule(
                        filePath: externalGitFile,
                        kind: .regex,
                        fieldOrPattern: #"version\s*=\s*"([^"]+)""#
                    )
                ],
                commitMessage: "chore(release): 6.0.0"
            )
            c.check("外部 Git 项目文件纳入发布结果", externalGitResult.updatedFiles.contains(externalGitFile))
            c.check(
                "外部 Git 项目版本文件已更新",
                try externalProject.read("version.txt").contains("6.0.0")
            )
            let externalSubject = try await output(
                externalProject,
                ["log", "-1", "--format=%s", "main"]
            )
            c.equal("外部 Git 项目生成发布提交", externalSubject, "chore(release): 6.0.0")
            let externalStatus = try await output(externalProject, ["status", "--porcelain"])
            c.equal("外部 Git 项目工作区保持干净", externalStatus, "")
            let externalRemoteMain = try await externalProject.executor.output(
                ["rev-parse", "refs/heads/main"],
                in: bareRemote
            )
            let externalLocalMain = try await output(externalProject, ["rev-parse", "main"])
            c.equal("外部 Git 项目版本提交已推送远端", externalRemoteMain, externalLocalMain)

            // 远端已有新提交（本地落后）时，自动同步并变基版本提交后推送，不再被 fetch first 拒绝。
            let upstreamClone = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-release-upstream-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: upstreamClone) }
            _ = try await externalProject.executor.runChecked(
                ["clone", "-q", "-b", "main", bareRemote.path, upstreamClone.path],
                in: FileManager.default.temporaryDirectory
            )
            _ = try await externalProject.executor.runChecked(
                ["config", "user.name", "Knot Upstream"],
                in: upstreamClone
            )
            _ = try await externalProject.executor.runChecked(
                ["config", "user.email", "upstream@knot.local"],
                in: upstreamClone
            )
            try "remote update\n".write(
                to: upstreamClone.appendingPathComponent("remote-update.txt"),
                atomically: true,
                encoding: .utf8
            )
            _ = try await externalProject.executor.runChecked(["add", "-A"], in: upstreamClone)
            _ = try await externalProject.executor.runChecked(
                ["commit", "-q", "-m", "remote update"],
                in: upstreamClone
            )
            _ = try await externalProject.executor.runChecked(
                ["push", "origin", "main"],
                in: upstreamClone
            )
            let behindResult = try await repo.mergeIntoReleaseBranch(
                source: "feature",
                releaseBranch: "release/6.1.0",
                baseBranch: "main",
                version: "6.1.0",
                versionRules: [
                    ReleaseVersionFileRule(
                        filePath: externalGitFile,
                        kind: .regex,
                        fieldOrPattern: #"version\s*=\s*"([^"]+)""#
                    )
                ],
                commitMessage: "chore(release): 6.1.0"
            )
            c.check("远端领先时外部版本文件仍纳入发布结果", behindResult.updatedFiles.contains(externalGitFile))
            c.check(
                "远端领先时外部版本文件自动变基并更新",
                try externalProject.read("version.txt").contains("6.1.0")
            )
            c.check(
                "远端领先时外部项目保留远端新提交",
                try externalProject.read("remote-update.txt") == "remote update\n"
            )
            let behindSubject = try await output(
                externalProject,
                ["log", "-1", "--format=%s", "main"]
            )
            c.equal("远端领先时版本提交位于最新", behindSubject, "chore(release): 6.1.0")
            let behindSubjects = try await output(
                externalProject,
                ["log", "--format=%s", "-3", "main"]
            )
            c.check("远端领先时自动变基保留远端提交", behindSubjects.contains("remote update"))
            let behindRemoteMain = try await externalProject.executor.output(
                ["rev-parse", "refs/heads/main"],
                in: bareRemote
            )
            let behindLocalMain = try await output(externalProject, ["rev-parse", "main"])
            c.equal("远端领先时变基后推送成功", behindRemoteMain, behindLocalMain)
            let behindStatus = try await output(externalProject, ["status", "--porcelain"])
            c.equal("远端领先时外部工作区保持干净", behindStatus, "")

            // 外部项目推送失败时，外部提交、文件与发布分支全部回滚。
            let noRemoteProject = try await GitFixture.make()
            defer { noRemoteProject.destroy() }
            try noRemoteProject.write("version.txt", "version = \"1.0.0\"\n")
            try await noRemoteProject.commitAll("no remote base")
            let noRemoteFile = noRemoteProject.url.appendingPathComponent("version.txt").path
            let noRemoteHeadBefore = try await output(noRemoteProject, ["rev-parse", "HEAD"])
            await c.expectThrows("外部项目无远端时推送失败") {
                _ = try await repo.mergeIntoReleaseBranch(
                    source: "feature",
                    releaseBranch: "release/7.0.0",
                    baseBranch: "main",
                    version: "7.0.0",
                    versionRules: [
                        ReleaseVersionFileRule(
                            filePath: noRemoteFile,
                            kind: .regex,
                            fieldOrPattern: #"version\s*=\s*"([^"]+)""#
                        )
                    ]
                )
            }
            c.equal(
                "外部推送失败恢复版本文件",
                try noRemoteProject.read("version.txt"),
                "version = \"1.0.0\"\n"
            )
            let noRemoteHeadAfter = try await output(noRemoteProject, ["rev-parse", "HEAD"])
            c.equal("外部推送失败恢复项目 HEAD", noRemoteHeadAfter, noRemoteHeadBefore)
            let noRemoteStatus = try await output(noRemoteProject, ["status", "--porcelain"])
            c.equal("外部推送失败恢复项目工作区", noRemoteStatus, "")
            let rolledBackRelease = try await fixture.git([
                "rev-parse", "--verify", "--quiet", "refs/heads/release/7.0.0"
            ])
            c.notEqual("外部推送失败回滚发布分支", rolledBackRelease.exitCode, 0)
        }

        await c.run("GitWrite applyVersionRulesToReleaseBranch") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            let repo = try await fixture.repository()

            try fixture.write(
                "package.json",
                "{\n  \"name\": \"demo\",\n  \"version\": \"1.0.0\"\n}\n"
            )
            try fixture.write(
                "Resources/Info.plist",
                """
                <plist version="1.0">
                <dict>
                  <key>CFBundleShortVersionString</key>
                  <string>1.0.0</string>
                </dict>
                </plist>
                """
            )
            try fixture.write("feature.txt", "base\n")
            try await fixture.commitAll("base")
            _ = try await fixture.gitChecked(["switch", "-c", "feature"])
            try fixture.write("feature.txt", "feature one\n")
            try await fixture.commitAll("feature one")
            _ = try await fixture.gitChecked(["switch", "main"])
            let mainBefore = try await output(fixture, ["rev-parse", "main"])

            // 第一步只合并，不改版本号：模拟生产发布执行到「修改版本号」节点前的状态。
            let mergeResult = try await repo.mergeIntoReleaseBranch(
                source: "feature",
                releaseBranch: "release/1.2.0",
                baseBranch: "main"
            )
            c.check("合并步骤创建发布分支", mergeResult.createdBranch)
            let packageAfterMerge = try await output(
                fixture,
                ["show", "release/1.2.0:package.json"]
            )
            c.check("合并步骤不修改版本号", packageAfterMerge.contains("\"version\": \"1.0.0\""))

            // 第二步按勾选的一条规则修改版本号：只改 package.json，不改 Info.plist。
            let versionResult = try await repo.applyVersionRulesToReleaseBranch(
                releaseBranch: "release/1.2.0",
                version: "1.2.0",
                versionRules: [
                    ReleaseVersionFileRule(
                        filePath: "package.json",
                        kind: .json,
                        fieldOrPattern: "version"
                    )
                ]
            )
            c.check("版本号步骤复用已有发布分支", !versionResult.createdBranch)
            c.equal("只返回勾选修改的文件", versionResult.updatedFiles, ["package.json"])
            let packageAfterVersion = try await output(
                fixture,
                ["show", "release/1.2.0:package.json"]
            )
            c.check("勾选文件版本号已更新", packageAfterVersion.contains("\"version\": \"1.2.0\""))
            let plistAfterVersion = try await output(
                fixture,
                ["show", "release/1.2.0:Resources/Info.plist"]
            )
            c.check("未勾选文件版本号保持不变", plistAfterVersion.contains("<string>1.0.0</string>"))
            let subject = try await output(
                fixture,
                ["log", "-1", "--format=%s", "release/1.2.0"]
            )
            c.equal("版本号步骤提交说明", subject, "chore(release): 1.2.0")
            let containsFeature = try await fixture.git([
                "merge-base", "--is-ancestor", "feature", "release/1.2.0"
            ])
            c.equal("版本号步骤保留已合并的来源分支", containsFeature.exitCode, 0)
            let mainAfter = try await output(fixture, ["rev-parse", "main"])
            c.equal("版本号步骤不修改主分支", mainAfter, mainBefore)
            let currentBranch = try await output(fixture, ["symbolic-ref", "--short", "HEAD"])
            c.equal("版本号步骤不切换当前分支", currentBranch, "main")

            // 再次按同一版本执行应无变化、不产生新提交。
            let releaseHead = try await output(fixture, ["rev-parse", "release/1.2.0"])
            let noChange = try await repo.applyVersionRulesToReleaseBranch(
                releaseBranch: "release/1.2.0",
                version: "1.2.0",
                versionRules: [
                    ReleaseVersionFileRule(
                        filePath: "package.json",
                        kind: .json,
                        fieldOrPattern: "version"
                    )
                ]
            )
            c.check("版本号未变化时无更新文件", noChange.updatedFiles.isEmpty)
            let releaseHeadAfterNoChange = try await output(
                fixture,
                ["rev-parse", "release/1.2.0"]
            )
            c.equal("版本号未变化时不移动发布分支", releaseHeadAfterNoChange, releaseHead)

            // 规则失败时发布分支必须保持不变。
            await c.expectThrows("版本号字段缺失失败") {
                _ = try await repo.applyVersionRulesToReleaseBranch(
                    releaseBranch: "release/1.2.0",
                    version: "9.9.9",
                    versionRules: [
                        ReleaseVersionFileRule(
                            filePath: "package.json",
                            kind: .json,
                            fieldOrPattern: "missingVersionField"
                        )
                    ]
                )
            }
            let releaseHeadAfterFailure = try await output(
                fixture,
                ["rev-parse", "release/1.2.0"]
            )
            c.equal("版本号步骤失败不移动发布分支", releaseHeadAfterFailure, releaseHead)

            await c.expectThrows("发布分支不存在时报错") {
                _ = try await repo.applyVersionRulesToReleaseBranch(
                    releaseBranch: "release/not-found",
                    version: "1.0.0",
                    versionRules: [
                        ReleaseVersionFileRule(
                            filePath: "package.json",
                            kind: .json,
                            fieldOrPattern: "version"
                        )
                    ]
                )
            }
        }

        await c.run("GitWrite mergeIntoReleaseBranch remote latest") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            let bareRemote = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-release-branch-remote-\(UUID().uuidString).git")
            defer { try? FileManager.default.removeItem(at: bareRemote) }
            let bareInit = try await fixture.executor.run(
                ["init", "--bare", bareRemote.path],
                in: FileManager.default.temporaryDirectory
            )
            c.equal("创建发布分支裸远端", bareInit.exitCode, 0)

            try fixture.write("base.txt", "base\n")
            try await fixture.commitAll("base")
            try await fixture.gitChecked(["remote", "add", "origin", bareRemote.path])
            try await fixture.gitChecked(["push", "-u", "origin", "main"])

            // 本地与远端都创建发布分支；本地的发布分支随后停留在旧提交。
            try await fixture.gitChecked(["branch", "release/7.96.6"])
            try await fixture.gitChecked(["push", "-u", "origin", "release/7.96.6"])

            let upstreamClone = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-release-upstream-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: upstreamClone) }
            _ = try await fixture.executor.runChecked(
                ["clone", "-q", "-b", "release/7.96.6", bareRemote.path, upstreamClone.path],
                in: FileManager.default.temporaryDirectory
            )
            _ = try await fixture.executor.runChecked(
                ["config", "user.name", "Release Upstream"],
                in: upstreamClone
            )
            _ = try await fixture.executor.runChecked(
                ["config", "user.email", "upstream@knot.local"],
                in: upstreamClone
            )
            try "remote release update\n".write(
                to: upstreamClone.appendingPathComponent("remote-release.txt"),
                atomically: true,
                encoding: .utf8
            )
            _ = try await fixture.executor.runChecked(["add", "-A"], in: upstreamClone)
            _ = try await fixture.executor.runChecked(
                ["commit", "-q", "-m", "remote release update"],
                in: upstreamClone
            )
            _ = try await fixture.executor.runChecked(
                ["push", "origin", "release/7.96.6"],
                in: upstreamClone
            )
            let remoteReleaseOID = try await fixture.executor.output(
                ["rev-parse", "refs/heads/release/7.96.6"],
                in: bareRemote
            )

            _ = try await fixture.gitChecked(["switch", "-c", "feature"])
            try fixture.write("feature.txt", "feature\n")
            try await fixture.commitAll("feature work")
            let featureOID = try await output(fixture, ["rev-parse", "feature"])
            _ = try await fixture.gitChecked(["switch", "main"])

            let repo = try await fixture.repository()
            let result = try await repo.mergeIntoReleaseBranch(
                source: "feature",
                releaseBranch: "release/7.96.6",
                baseBranch: "main"
            )
            c.check("同步远端后复用本地发布分支", !result.createdBranch)
            let containsRemote = try await fixture.git([
                "merge-base", "--is-ancestor", remoteReleaseOID, "release/7.96.6"
            ])
            c.equal("发布分支保留远端新提交", containsRemote.exitCode, 0)
            let containsFeature = try await fixture.git([
                "merge-base", "--is-ancestor", featureOID, "release/7.96.6"
            ])
            c.equal("发布分支包含来源分支提交", containsFeature.exitCode, 0)

            try await repo.push(branch: "release/7.96.6", setUpstream: true)
            let localReleaseOID = try await output(fixture, ["rev-parse", "release/7.96.6"])
            let pushedRemoteOID = try await fixture.executor.output(
                ["rev-parse", "refs/heads/release/7.96.6"],
                in: bareRemote
            )
            c.equal("远端领先时发布分支推送成功", pushedRemoteOID, localReleaseOID)
        }

        await c.run("GitWrite prepareTestBranch publish flow") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            let bareRemote = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-test-branch-remote-\(UUID().uuidString).git")
            defer { try? FileManager.default.removeItem(at: bareRemote) }
            let bareInit = try await fixture.executor.run(
                ["init", "--bare", bareRemote.path],
                in: FileManager.default.temporaryDirectory
            )
            c.equal("创建测试分支裸远端", bareInit.exitCode, 0)

            try fixture.write("base.txt", "base\n")
            try await fixture.commitAll("base")
            let baseOID = try await output(fixture, ["rev-parse", "main"])
            try await fixture.gitChecked(["remote", "add", "origin", bareRemote.path])
            try await fixture.gitChecked(["push", "-u", "origin", "main"])

            try await fixture.gitChecked(["switch", "-c", "test"])
            try fixture.write("test.txt", "test latest\n")
            try await fixture.commitAll("test latest")
            let testLatestOID = try await output(fixture, ["rev-parse", "test"])
            try await fixture.gitChecked(["push", "-u", "origin", "test"])

            try await fixture.gitChecked(["switch", "main"])
            try await fixture.gitChecked(["switch", "-c", "feature"])
            try fixture.write("feature.txt", "feature work\n")
            try await fixture.commitAll("feature work")
            let featureOID = try await output(fixture, ["rev-parse", "feature"])

            // 本地测试分支回退到旧提交，远端仍保留最新提交。
            try await fixture.gitChecked(["branch", "-f", "test", baseOID])
            let repo = try await fixture.repository()
            try await repo.prepareTestBranch(name: "test")
            let pulledTestOID = try await output(fixture, ["rev-parse", "test"])
            c.equal("测试分支拉取到远端最新提交", pulledTestOID, testLatestOID)

            try await repo.mergeIntoBranch(source: "feature", target: "test")
            let containsFeature = try await fixture.git([
                "merge-base", "--is-ancestor", featureOID, "test"
            ])
            c.equal("来源分支已合并到测试分支", containsFeature.exitCode, 0)

            try await repo.push(branch: "test", setUpstream: true)
            let localTestOID = try await output(fixture, ["rev-parse", "test"])
            let remoteTestOID = try await fixture.executor.output(
                ["rev-parse", "refs/heads/test"],
                in: bareRemote
            )
            c.equal("测试分支合并后已推送远端", remoteTestOID, localTestOID)
        }

        await c.run("AIResolvedConflictSuggestionParser") {
            let response = """
            【解决说明】
            - 合并双方逻辑并保留新字段
            【完整文件内容】
            ```swift
            let a = 1
            let b = 2
            ```
            """
            let parsed = AIResolvedConflictSuggestionParser.parse(response)
            c.check("解析冲突解决说明", parsed.explanation.contains("合并双方逻辑"))
            c.equal("提取完整文件内容", parsed.resolvedContent, "let a = 1\nlet b = 2")
            let noBlock = AIResolvedConflictSuggestionParser.parse("仅返回说明，没有代码块")
            c.check("无代码块时不返回可应用内容", noBlock.resolvedContent == nil)
            c.check("无代码块时保留说明", noBlock.explanation.contains("仅返回说明"))
        }

        await c.run("GitWrite mergeIntoReleaseBranch remote source and base latest") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            let bareRemote = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-release-source-base-\(UUID().uuidString).git")
            defer { try? FileManager.default.removeItem(at: bareRemote) }
            let bareInit = try await fixture.executor.run(
                ["init", "--bare", bareRemote.path],
                in: FileManager.default.temporaryDirectory
            )
            c.equal("创建远端仓库", bareInit.exitCode, 0)

            try fixture.write("base.txt", "base\n")
            try await fixture.commitAll("base")
            try await fixture.gitChecked(["remote", "add", "origin", bareRemote.path])
            try await fixture.gitChecked(["push", "-u", "origin", "main"])
            let baseOID = try await output(fixture, ["rev-parse", "main"])

            try await fixture.gitChecked(["switch", "-c", "feature"])
            try fixture.write("feature.txt", "local feature\n")
            try await fixture.commitAll("local feature")
            let localFeatureOID = try await output(fixture, ["rev-parse", "feature"])
            try await fixture.gitChecked(["push", "-u", "origin", "feature"])
            _ = try await fixture.gitChecked(["switch", "main"])

            func pushRemoteCommit(branch: String, file: String, message: String) async throws -> String {
                let clone = FileManager.default.temporaryDirectory
                    .appendingPathComponent("knot-release-upstream-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: clone) }
                _ = try await fixture.executor.runChecked(
                    ["clone", "-q", "-b", branch, bareRemote.path, clone.path],
                    in: FileManager.default.temporaryDirectory
                )
                _ = try await fixture.executor.runChecked(
                    ["config", "user.name", "Remote Update"],
                    in: clone
                )
                _ = try await fixture.executor.runChecked(
                    ["config", "user.email", "remote@knot.local"],
                    in: clone
                )
                try "\(message)\n".write(
                    to: clone.appendingPathComponent(file),
                    atomically: true,
                    encoding: .utf8
                )
                _ = try await fixture.executor.runChecked(["add", "-A"], in: clone)
                _ = try await fixture.executor.runChecked(
                    ["commit", "-q", "-m", message],
                    in: clone
                )
                _ = try await fixture.executor.runChecked(["push", "origin", branch], in: clone)
                return try await fixture.executor.output(
                    ["rev-parse", "refs/heads/\(branch)"],
                    in: bareRemote
                )
            }

            let remoteMainOID = try await pushRemoteCommit(
                branch: "main",
                file: "remote-base.txt",
                message: "remote base update"
            )
            let remoteFeatureOID = try await pushRemoteCommit(
                branch: "feature",
                file: "remote-feature.txt",
                message: "remote feature update"
            )
            let localMainBefore = try await output(fixture, ["rev-parse", "main"])
            c.notEqual("本地基线落后远端", localMainBefore, remoteMainOID)

            let repo = try await fixture.repository()
            let result = try await repo.mergeIntoReleaseBranch(
                source: "feature",
                releaseBranch: "release/1.0.0",
                baseBranch: "main"
            )
            c.check("从最新基线创建发布分支", result.createdBranch)
            for (label, oid) in [
                ("远端基线提交", remoteMainOID),
                ("本地来源提交", localFeatureOID),
                ("远端来源提交", remoteFeatureOID),
            ] {
                let contains = try await fixture.git([
                    "merge-base", "--is-ancestor", oid, "release/1.0.0"
                ])
                c.equal("发布分支包含\(label)", contains.exitCode, 0)
            }
            let localMainAfter = try await output(fixture, ["rev-parse", "main"])
            c.equal("未修改本地基线引用", localMainAfter, baseOID)
        }

        await c.run("ReleaseIntegrationCredentialScope") {
            let droneBase = ReleaseIntegrationCredentialScope.droneTokenAccount(
                serverURL: "https://drone.example.com/"
            )
            let droneVariant = ReleaseIntegrationCredentialScope.droneTokenAccount(
                serverURL: "HTTPS://DRONE.EXAMPLE.COM/extra/path?ignored=1"
            )
            c.check("Drone 令牌账户非空", droneBase != nil)
            c.equal("不同项目解析到同一 Drone 服务地址共享令牌账户", droneVariant, droneBase)
            c.notEqual(
                "不同端口的 Drone 使用不同令牌账户",
                ReleaseIntegrationCredentialScope.droneTokenAccount(
                    serverURL: "https://drone.example.com:8443"
                ),
                droneBase
            )
            c.check(
                "非法 Drone 地址不生成共享令牌账户",
                ReleaseIntegrationCredentialScope.droneTokenAccount(serverURL: "ftp://drone.example.com") == nil
            )

            let argoBase = ReleaseIntegrationCredentialScope.argoCDTokenAccount(
                serverURL: "https://argo.example.com/argocd/"
            )
            let argoVariant = ReleaseIntegrationCredentialScope.argoCDTokenAccount(
                serverURL: "https://ARGO.example.com/argocd"
            )
            c.check("Argo CD 令牌账户非空", argoBase != nil)
            c.equal("Argo CD 子路径与尾部斜杠不影响共享令牌账户", argoVariant, argoBase)
            c.notEqual(
                "不同部署路径的 Argo CD 使用不同令牌账户",
                ReleaseIntegrationCredentialScope.argoCDTokenAccount(
                    serverURL: "https://argo.example.com/other"
                ),
                argoBase
            )
            c.check(
                "空地址不生成 Argo CD 共享令牌账户",
                ReleaseIntegrationCredentialScope.argoCDTokenAccount(serverURL: "  ") == nil
            )
        }

        await c.run("ReleaseProjectConfigurationsRestore") {
            let suite = "com.knot.selftest.project-integrations.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suite) else {
                c.check("创建项目服务配置测试域", false)
                return
            }
            defer { defaults.removePersistentDomain(forName: suite) }

            let droneA = ReleaseDroneConfiguration(
                name: "A Drone",
                serverURL: "https://drone-a.example.com",
                repository: "team/a",
                promoteTargets: ["test"]
            )
            let droneB = ReleaseDroneConfiguration(
                name: "B Drone",
                serverURL: "https://drone-b.example.com",
                repository: "team/b",
                promoteTargets: ["prod"]
            )
            let droneC = ReleaseDroneConfiguration(
                name: "C Drone",
                serverURL: "https://drone-c.example.com",
                repository: "team/c",
                promoteTargets: ["test"]
            )
            let argoA = ReleaseArgoCDConfiguration(
                name: "A Argo",
                serverURL: "https://argo-a.example.com",
                application: "app-a",
                target: "api"
            )
            let argoB = ReleaseArgoCDConfiguration(
                name: "B Argo",
                serverURL: "https://argo-b.example.com",
                application: "app-b",
                target: "api"
            )
            let profileA = ReleaseProjectProfile(
                workflowNodes: [
                    .waitVersionTagBuild(droneConfigID: droneA.id, tagTemplate: "{version}"),
                ],
                droneConfigurations: [droneA],
                argoCDConfigurations: [argoA],
                testWorkflowNodes: [
                    .droneBuild(droneConfigID: droneA.id),
                    .argocdDeploy(argoCDConfigID: argoA.id),
                ]
            )
            let profileB = ReleaseProjectProfile(
                workflowNodes: [
                    .waitVersionTagBuild(droneConfigID: droneB.id, tagTemplate: "{version}"),
                ],
                droneConfigurations: [droneB],
                argoCDConfigurations: [argoB],
                testWorkflowNodes: [
                    .droneBuild(droneConfigID: droneB.id),
                    .argocdDeploy(argoCDConfigID: argoB.id),
                ]
            )
            let profileC = ReleaseProjectProfile(
                droneConfigurations: [],
                argoCDConfigurations: [],
                testWorkflowNodes: [.droneBuild(droneConfigID: droneC.id)]
            )
            let identityA = ReleaseProjectIdentity.resolve(
                remoteURL: "git@github.com:dingteam/app-a.git",
                repositoryURL: URL(fileURLWithPath: "/tmp/app-a")
            )
            let identityB = ReleaseProjectIdentity.resolve(
                remoteURL: "git@github.com:dingteam/app-b.git",
                repositoryURL: URL(fileURLWithPath: "/tmp/app-b")
            )
            let identityC = ReleaseProjectIdentity.resolve(
                remoteURL: "git@github.com:dingteam/app-c.git",
                repositoryURL: URL(fileURLWithPath: "/tmp/app-c")
            )
            ReleaseProjectProfileStore.save(profileA, for: identityA, defaults: defaults)
            ReleaseProjectProfileStore.save(profileB, for: identityB, defaults: defaults)
            ReleaseProjectProfileStore.save(profileC, for: identityC, defaults: defaults)

            let editedDroneA = ReleaseDroneConfiguration(
                id: droneA.id,
                name: "A Drone Edited",
                serverURL: droneA.serverURL,
                repository: "team/a-updated",
                promoteTargets: ["test", "staging"]
            )
            let editedArgoA = ReleaseArgoCDConfiguration(
                id: argoA.id,
                name: "A Argo Edited",
                serverURL: argoA.serverURL,
                application: "app-a-updated",
                target: "api"
            )
            let orphanDrone = ReleaseDroneConfiguration(
                name: "Orphan",
                serverURL: "https://orphan.example.com",
                repository: "team/orphan"
            )
            defaults.set(
                try JSONEncoder().encode([editedDroneA, droneB, droneC, orphanDrone]),
                forKey: "settings.release.sharedDroneConfigurations"
            )
            defaults.set(
                try JSONEncoder().encode([editedArgoA, argoB]),
                forKey: "settings.release.sharedArgoCDConfigurations"
            )
            defaults.set(true, forKey: "settings.release.sharedIntegrationConfigurationsMigrated")

            ReleaseProjectProfileStore.restoreProjectIntegrationConfigurationsIfNeeded(defaults: defaults)
            ReleaseProjectProfileStore.restoreProjectIntegrationConfigurationsIfNeeded(defaults: defaults)

            let storedA = ReleaseProjectProfileStore.profile(for: identityA, defaults: defaults)
            let storedB = ReleaseProjectProfileStore.profile(for: identityB, defaults: defaults)
            let storedC = ReleaseProjectProfileStore.profile(for: identityC, defaults: defaults)

            c.equal("项目 A 保留自己的 Drone 配置", storedA.droneConfigurations.count, 1)
            c.equal(
                "项目 A 采用全局模式编辑后的 Drone 配置内容",
                storedA.droneConfigurations.first?.repository,
                "team/a-updated"
            )
            c.equal(
                "项目 A 保留自己的 Argo CD 配置",
                storedA.argoCDConfigurations.first?.application,
                "app-a-updated"
            )
            c.equal("项目 B 保留自己的 Drone 配置", storedB.droneConfigurations.first?.serverURL, droneB.serverURL)
            c.equal("项目 B 保留自己的 Argo CD 配置", storedB.argoCDConfigurations.first?.serverURL, argoB.serverURL)
            c.equal("全局模式新建且被节点引用的 Drone 恢复到项目 C", storedC.droneConfigurations.first?.id, droneC.id)
            c.check(
                "未被任何项目节点引用的旧全局配置不会混入项目",
                !storedA.droneConfigurations.contains(where: { $0.id == orphanDrone.id })
                    && !storedB.droneConfigurations.contains(where: { $0.id == orphanDrone.id })
                    && !storedC.droneConfigurations.contains(where: { $0.id == orphanDrone.id })
            )
            c.equal(
                "项目 A 的 Drone 节点通过项目内配置解析",
                storedA.testWorkflowNodes.first { $0.kind == .droneBuild }?
                    .integrationID
                    .flatMap { storedA.droneConfiguration(id: $0) }?
                    .name,
                "A Drone Edited"
            )
            c.equal(
                "项目 A 的 Argo CD 节点通过项目内配置解析",
                storedA.testWorkflowNodes.first { $0.kind == .argocdDeploy }?
                    .integrationID
                    .flatMap { storedA.argoCDConfiguration(id: $0) }?
                    .application,
                "app-a-updated"
            )
            c.check(
                "项目 A 不能解析到项目 B 的 Drone 配置",
                storedA.droneConfiguration(id: droneB.id) == nil
            )
            c.check(
                "恢复后清除旧全局 Drone 配置存储",
                defaults.data(forKey: "settings.release.sharedDroneConfigurations") == nil
            )
            c.check(
                "恢复后清除旧全局 Argo CD 配置存储",
                defaults.data(forKey: "settings.release.sharedArgoCDConfigurations") == nil
            )
            c.check(
                "恢复完成标记已写入",
                defaults.bool(forKey: "settings.release.projectIntegrationConfigurationsRestored")
            )
        }

        await c.run("ReleaseVersionRule YAML selection and range") {
            let yaml = """
            images:
              - name: registry.example.com/team/app
                newTag: 7.97.1
            """
            let ns = yaml as NSString
            let valueRange = ns.range(of: "7.97.1")
            c.equal(
                "框选 YAML 值自动识别前面的变量名",
                VersionRulePatternGenerator.yamlFieldName(in: yaml, selectedRange: valueRange),
                "newTag"
            )
            let keyRange = ns.range(of: "newTag")
            c.equal(
                "框选 YAML 变量名本身也识别为字段规则",
                VersionRulePatternGenerator.yamlFieldName(in: yaml, selectedRange: keyRange),
                "newTag"
            )
            c.check(
                "非 YAML 映射行不误识别字段",
                VersionRulePatternGenerator.yamlFieldName(
                    in: "just some text 1.2.3",
                    selectedRange: (("just some text 1.2.3") as NSString).range(of: "1.2.3")
                ) == nil
            )
            let rule = ReleaseVersionFileRule(
                filePath: "kustomization.yaml",
                kind: .yaml,
                fieldOrPattern: "newTag"
            )
            c.equal("YAML 字段规则可定位已保存选区", rule.matchedValueRange(in: yaml), valueRange)
            c.equal("YAML 字段规则读取当前版本", try rule.readingVersion(from: yaml), "7.97.1")
            let updated = try rule.applying(to: yaml, version: "7.98.0")
            c.check("YAML 字段规则按变量名更新值", updated.contains("newTag: 7.98.0"))
        }

        await c.run("GitOpsVersionRuleAnalyzer") {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("knot-gitops-analyzer-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let fm = FileManager.default
            func write(_ relative: String, _ content: String) throws -> URL {
                let url = root.appendingPathComponent(relative)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try content.write(to: url, atomically: true, encoding: .utf8)
                return url
            }
            try fm.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
            let selected = try write(
                "production/dingtalk/dingteam-apps-perf/kustomization.yaml",
                """
                images:
                  - name: registry.example.com/team/dingteam-apps-perf-start
                    newTag: 7.97.1
                  - name: registry.example.com/team/dingteam-apps-perf-start-gray
                    newTag: 7.97.1
                #    newTag: 7.48.5
                """
            )
            _ = try write(
                "production/feishu/dingteam-apps-perf/kustomization.yaml",
                """
                images:
                  - name: registry.example.com/team/dingteam-apps-perf-start
                    newTag: 7.97.1
                """
            )
            _ = try write(
                "pre/dingtalk/dingteam-apps-perf/kustomization.yaml",
                """
                images:
                  - name: registry.example.com/team/dingteam-apps-perf-start
                    newTag: 7.5.0
                """
            )
            _ = try write(
                "base/dingteam-apps-perf/kustomization.yaml",
                """
                resources:
                - deployment.yaml
                """
            )
            _ = try write(
                "production/dingtalk/other-app/kustomization.yaml",
                """
                images:
                  - name: other
                    newTag: 1.0.0
                """
            )
            let result = GitOpsVersionRuleAnalyzer.analyze(selectedFileURL: selected)
            c.equal("自动分析生成全部环境规则", result.rules.count, 4)
            c.equal("自动分析跳过非环境模板目录", result.analyzedFiles.count, 3)
            c.check(
                "自动分析为多镜像环境生成正则规则",
                result.rules.filter { $0.kind == .regex }.count == 2
            )
            c.check(
                "自动分析为单版本字段环境生成 YAML 字段规则",
                result.rules.filter { $0.kind == .yaml && $0.fieldOrPattern == "newTag" }.count == 2
            )
            let dingtalkRules = result.rules.filter {
                $0.filePath.hasSuffix("production/dingtalk/dingteam-apps-perf/kustomization.yaml")
            }
            c.equal("多镜像环境为每个 newTag 生成规则", dingtalkRules.count, 2)
            for rule in dingtalkRules {
                c.equal("自动生成规则可读取当前版本", try rule.readingVersion(from: try String(contentsOf: selected, encoding: .utf8)), "7.97.1")
            }
            if let firstRule = dingtalkRules.first {
                let original = try String(contentsOf: selected, encoding: .utf8)
                let updated = try firstRule.applying(to: original, version: "7.98.0")
                c.check("多镜像规则只更新对应镜像的 newTag", updated.contains("newTag: 7.98.0") && updated.contains("newTag: 7.97.1"))
            }
        }

        await c.run("Drone wait timeout settings") {
            let suite = "com.knot.selftest.drone-timeout.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suite) else {
                c.check("创建 Drone 超时测试域", false)
                return
            }
            defer { defaults.removePersistentDomain(forName: suite) }
            c.check("默认 Drone 等待无限超时", DroneWaitTimeoutSettings.waitTimeout(from: defaults) == nil)
            defaults.set(15, forKey: DroneWaitTimeoutSettings.minutesKey)
            c.equal("可配置 Drone 最大等待分钟数", DroneWaitTimeoutSettings.waitTimeout(from: defaults), 900)
            defaults.set(0, forKey: DroneWaitTimeoutSettings.minutesKey)
            c.check("等待超时设为 0 表示无限等待", DroneWaitTimeoutSettings.waitTimeout(from: defaults) == nil)
            c.equal(
                "等待超时分钟数上限保护",
                DroneWaitTimeoutSettings.normalizedMinutes(Int.max),
                DroneWaitTimeoutSettings.maximumMinutes
            )
        }

        await c.run("GitWrite merge conflict resolver") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            let repo = try await fixture.repository()
            try fixture.write("shared.txt", "base\n")
            try await fixture.commitAll("base")
            _ = try await fixture.gitChecked(["switch", "-c", "feature"])
            try fixture.write("shared.txt", "feature\n")
            try await fixture.commitAll("feature")
            _ = try await fixture.gitChecked(["switch", "main"])
            try fixture.write("shared.txt", "main\n")
            try await fixture.commitAll("main")
            _ = try await fixture.gitChecked(["branch", "target"])
            _ = try await fixture.gitChecked(["branch", "release-base"])
            try await repo.mergeIntoBranch(
                source: "feature",
                target: "target",
                conflictResolver: { file in
                    file.path == "shared.txt" ? "resolved by AI\n" : nil
                }
            )
            let targetContent = try await output(fixture, ["show", "target:shared.txt"])
            c.equal("测试分支临时工作树冲突由解决器完成合并", targetContent, "resolved by AI")
            let mainContent = try fixture.read("shared.txt")
            c.equal("临时工作树解决冲突不污染当前分支", mainContent, "main\n")

            try await repo.mergeIntoBranch(
                source: "feature",
                target: "main",
                conflictResolver: { file in
                    file.path == "shared.txt" ? "resolved current\n" : nil
                }
            )
            let mainAfter = try fixture.read("shared.txt")
            c.equal("当前分支冲突由解决器完成合并提交", mainAfter, "resolved current\n")
            let staged = try await output(fixture, ["status", "--porcelain"])
            c.equal("当前分支冲突解决后工作区干净", staged, "")

            let releaseResult = try await repo.mergeIntoReleaseBranch(
                source: "feature",
                releaseBranch: "release/ai-resolve",
                baseBranch: "release-base",
                conflictResolver: { file in
                    file.path == "shared.txt" ? "resolved release\n" : nil
                }
            )
            c.check("发布分支冲突由解决器完成合并", releaseResult.createdBranch)
            let releaseContent = try await output(fixture, ["show", "release/ai-resolve:shared.txt"])
            c.equal("发布分支合并结果包含解决后内容", releaseContent, "resolved release")
        }

        await runConcurrencyCheck(c)
    }

    public static func runConcurrencyCheck(_ c: Checker) async {
        await c.run("MergeReference concurrency") {
            let fixture = try await GitFixture.make()
            defer { fixture.destroy() }
            try fixture.write(
                "Sources/Target.swift",
                "func target() {\n    print(\"old\")\n}\n"
            )
            try fixture.write(
                "Sources/Caller.swift",
                "func caller() {\n    target()\n}\n"
            )
            try await fixture.commitAll("base")
            _ = try await fixture.gitChecked(["switch", "-c", "feature"])
            try fixture.write(
                "Sources/Target.swift",
                "func target() {\n    print(\"new\")\n}\n"
            )
            try fixture.write(
                "Sources/Caller.swift",
                "func caller() {\n    print(\"changed\")\n    target()\n}\n"
            )
            try await fixture.commitAll("feature")
            let repo = try await fixture.repository()
            let review = try await repo.mergeReviewDiff(source: "feature", target: "main")
            let single = try await repo.mergeReferenceAnalysis(
                for: review,
                maxConcurrency: 1
            )
            let parallel = try await repo.mergeReferenceAnalysis(
                for: review,
                maxConcurrency: 4
            )
            c.check("并发分析产生引用树", !parallel.tree.isEmpty)
            c.equal("并发与串行分析结果一致", parallel, single)
        }
    }

    private static func output(_ fixture: GitFixture, _ args: [String]) async throws -> String {
        let result = try await fixture.git(args)
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(
                arguments: args,
                exitCode: result.exitCode,
                message: result.stderrString
            )
        }
        return result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
