import DesignSystem
import GitKit
import SwiftUI

/// 设置 → 发布：配置发布分支前缀、基线分支、版本号文件规则与一键创建发布步骤。
struct ReleaseSettingsPane: View {
    @AppStorage(ReleaseAutomationSettings.prefixesKey)
    private var branchPrefixesRaw = ReleaseAutomationSettings.defaultPrefixes
    @AppStorage(ReleaseAutomationSettings.baseBranchKey)
    private var baseBranch = ""
    @AppStorage(ReleaseAutomationSettings.updateVersionKey)
    private var updateVersionEnabled = ReleaseAutomationSettings.defaultUpdateVersion
    @AppStorage(ReleaseAutomationSettings.pushKey)
    private var pushEnabled = ReleaseAutomationSettings.defaultPush
    @AppStorage(ReleaseAutomationSettings.createPullRequestKey)
    private var createPullRequestEnabled = ReleaseAutomationSettings.defaultCreatePullRequest
    @AppStorage(ReleaseAutomationSettings.commitMessageKey)
    private var commitMessageTemplate = ReleaseAutomationSettings.defaultCommitMessage
    @AppStorage(ReleaseAutomationSettings.pullRequestTitleKey)
    private var pullRequestTitleTemplate = ReleaseAutomationSettings.defaultPullRequestTitle

    @State private var rules: [ReleaseVersionFileRule] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("发布分支规则") {
                SettingsInfoCard(
                    title: "发布分支选择",
                    description: "「合并到发布分支」默认只展示匹配前缀的本地分支，也可在弹窗中搜索远端分支；输入不存在的分支名时会从基线分支自动创建。"
                )
                SettingsFieldRow(
                    title: "分支前缀",
                    placeholder: "release/",
                    text: $branchPrefixesRaw
                )
                Text(verbatim: L10n.t("多个前缀用逗号分隔，例如 release/, hotfix/；留空表示展示全部分支。"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 14)
                    .fixedSize(horizontal: false, vertical: true)
                SettingsFieldRow(
                    title: "基线分支",
                    placeholder: modelDefaultBasePlaceholder,
                    text: $baseBranch
                )
                Text(verbatim: L10n.t("留空时使用当前仓库的主分支（main / master）。"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 14)
            }

            section("版本号文件规则") {
                SettingsInfoCard(
                    title: "一键创建发布时修改版本号",
                    description: "按顺序替换指定文件中的版本号并提交到发布分支。JSON/Plist 支持字段名；正则模式需包含一个捕获组匹配当前版本号。"
                )
                if rules.isEmpty {
                    Text(L10n.t("尚未配置版本号文件规则；一键创建发布将跳过版本修改。"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 8) {
                        ForEach($rules) { $rule in
                            versionRuleRow(rule: $rule)
                        }
                    }
                }
                HStack(spacing: 8) {
                    Button(L10n.t("添加版本文件规则")) {
                        rules.append(
                            ReleaseVersionFileRule(
                                filePath: "",
                                kind: .json,
                                fieldOrPattern: "version"
                            )
                        )
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
            }

            section("一键创建发布步骤") {
                SettingsCard(
                    "更新版本号文件",
                    description: "合并来源分支后按规则修改版本号并提交；规则为空时自动跳过。",
                    isOn: $updateVersionEnabled
                )
                SettingsCard(
                    "推送发布分支",
                    description: "准备完成后推送发布分支到远端；关闭后不会创建合并请求。",
                    isOn: $pushEnabled
                )
                SettingsCard(
                    "创建合并主分支的请求",
                    description: "推送后通过 GitHub API 创建或复用 release → 主分支的 Pull Request，需要先在 GitHub 设置中保存令牌。",
                    isOn: $createPullRequestEnabled
                )
                SettingsFieldRow(
                    title: "提交说明",
                    placeholder: ReleaseAutomationSettings.defaultCommitMessage,
                    text: $commitMessageTemplate
                )
                Text(verbatim: L10n.t("支持占位符：{version}、{branch}、{base}、{source}。"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 14)
                SettingsFieldRow(
                    title: "合并请求标题",
                    placeholder: ReleaseAutomationSettings.defaultPullRequestTitle,
                    text: $pullRequestTitleTemplate
                )
            }
        }
        .onAppear {
            rules = ReleaseAutomationSettings.loadVersionRules()
        }
        .onChange(of: rules) { _, newValue in
            ReleaseAutomationSettings.saveVersionRules(newValue)
        }
    }

    private var modelDefaultBasePlaceholder: String {
        L10n.t("自动（main / master）")
    }

    private func section<Content: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(KnotTheme.Fonts.calloutSemibold)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 8) {
                content()
            }
        }
    }

    private func kindTitle(_ kind: ReleaseVersionFileRule.Kind) -> String {
        switch kind {
        case .json: return "JSON"
        case .plist: return "Plist"
        case .regex: return L10n.t("正则")
        }
    }

    private func kindPlaceholder(_ kind: ReleaseVersionFileRule.Kind) -> String {
        switch kind {
        case .json: return "字段名，例如 version"
        case .plist: return "字段名，例如 CFBundleShortVersionString"
        case .regex: return L10n.t("正则（捕获组 1 为版本号）")
        }
    }

    private func versionRuleRow(
        rule: Binding<ReleaseVersionFileRule>
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                TextField(
                    "",
                    text: rule.filePath,
                    prompt: Text(L10n.t("文件路径，例如 package.json 或 Resources/Info.plist"))
                )
                .textFieldStyle(.plain)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .knotFieldSurface()

                Picker("", selection: rule.kind) {
                    ForEach(ReleaseVersionFileRule.Kind.allCases, id: \.self) { kind in
                        Text(verbatim: kindTitle(kind)).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(width: 100)

                Button {
                    let id = rule.wrappedValue.id
                    rules.removeAll { $0.id == id }
                } label: {
                    Image(systemName: "trash")
                        .font(KnotTheme.Fonts.captionMedium)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(L10n.t("删除版本文件规则"))
            }
            TextField(
                "",
                text: rule.fieldOrPattern,
                prompt: Text(kindPlaceholder(rule.wrappedValue.kind))
            )
            .textFieldStyle(.plain)
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            .knotFieldSurface()
        }
        .padding(11)
        .background(
            KnotTheme.Colors.nimbleCardBackground.opacity(0.7),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
        )
    }
}
