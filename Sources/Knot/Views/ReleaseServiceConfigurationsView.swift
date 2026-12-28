import DesignSystem
import PlatformKit
import SwiftUI

/// 发布设置中的独立服务配置页：多个命名 Drone / Argo CD 配置，供发布流程节点引用。
struct ReleaseServiceConfigurationsView: View {
    @Binding var profile: ReleaseProjectProfile
    @Binding var droneConfigurations: [ReleaseDroneConfiguration]
    @Binding var argoCDConfigurations: [ReleaseArgoCDConfiguration]
    @AppStorage(DroneWaitTimeoutSettings.minutesKey)
    private var droneWaitTimeoutMinutes = DroneWaitTimeoutSettings.defaultMinutes
    @State private var lastFiniteDroneTimeout = 30

    @State private var droneTokenInputs: [UUID: String] = [:]
    @State private var droneTokenSaved: [UUID: Bool] = [:]
    @State private var droneTokenMessages: [UUID: String] = [:]
    @State private var droneTokenErrors: [UUID: Bool] = [:]
    @State private var argoTokenInputs: [UUID: String] = [:]
    @State private var argoTokenSaved: [UUID: Bool] = [:]
    @State private var argoTokenMessages: [UUID: String] = [:]
    @State private var argoTokenErrors: [UUID: Bool] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsInfoCard(
                title: "Drone 与 Argo CD 配置",
                description: "在当前项目中维护多个带名称的 Drone / Argo CD 配置；配置只保存在本项目。访问令牌按服务地址全局共享并保存在统一加密凭据库中（主密钥保存在本地应用支持目录的密钥文件中，读取时不经过系统钥匙串，也不会弹出密码框），不同项目引用同一服务地址时只需保存一次令牌。"
            )
            .knotSettingsCardSurface()

            droneWaitTimeoutSection
            droneSection
            argoSection
        }
        .onAppear {
            if droneWaitTimeoutMinutes > 0 {
                lastFiniteDroneTimeout = droneWaitTimeoutMinutes
            }
        }
        .task { await refreshTokenStates() }
        .onChange(of: droneConfigurations.map(\.id)) { _, _ in
            Task { await refreshTokenStates() }
        }
        .onChange(of: droneConfigurations.map(\.serverURL)) { _, _ in
            Task { await refreshTokenStates() }
        }
        .onChange(of: argoCDConfigurations.map(\.id)) { _, _ in
            Task { await refreshTokenStates() }
        }
        .onChange(of: argoCDConfigurations.map(\.serverURL)) { _, _ in
            Task { await refreshTokenStates() }
        }
    }

    private var droneUnlimitedBinding: Binding<Bool> {
        Binding(
            get: { droneWaitTimeoutMinutes == 0 },
            set: { unlimited in
                if unlimited {
                    if droneWaitTimeoutMinutes > 0 {
                        lastFiniteDroneTimeout = droneWaitTimeoutMinutes
                    }
                    droneWaitTimeoutMinutes = 0
                } else if droneWaitTimeoutMinutes == 0 {
                    droneWaitTimeoutMinutes = max(1, lastFiniteDroneTimeout)
                }
            }
        )
    }

    private var droneTimeoutMinutesBinding: Binding<Int> {
        Binding(
            get: { droneWaitTimeoutMinutes },
            set: { newValue in
                let normalized = DroneWaitTimeoutSettings.normalizedMinutes(newValue)
                droneWaitTimeoutMinutes = normalized
                if normalized > 0 { lastFiniteDroneTimeout = normalized }
            }
        )
    }

    private var droneWaitTimeoutSection: some View {
        section("Drone 等待设置") {
            SettingsInfoCard(
                title: "等待 Drone 超时",
                description: "测试发布与生产发布等待 Drone 创建构建及构建完成时生效。开启无限等待后不会自动超时；关闭后可设置最大等待分钟数。"
            )
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("无限等待（不设置最大超时）"))
                        .font(KnotTheme.Fonts.calloutLargeSemibold)
                    Text(L10n.t("开启后测试与生产发布等待 Drone 构建时不会因超时失败。"))
                        .font(KnotTheme.Fonts.bodyLarge)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle("", isOn: droneUnlimitedBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            if droneWaitTimeoutMinutes > 0 {
                HStack(spacing: 8) {
                    Text(L10n.t("最大等待时间"))
                        .font(KnotTheme.Fonts.calloutSemibold)
                    TextField(
                        "",
                        value: droneTimeoutMinutesBinding,
                        format: .number
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .multilineTextAlignment(.trailing)
                    .knotFieldSurface()
                    .frame(width: 84)
                    Text(L10n.t("分钟"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 4)
            } else {
                Text(L10n.t("当前为无限等待，不设置 Drone 等待超时时间。"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Drone

    private var droneSection: some View {
        section("Drone 配置") {
            HStack(spacing: 8) {
                Text(verbatim: L10n.tFormat("已配置 %d 个 Drone 配置", droneConfigurations.count))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button {
                    let index = droneConfigurations.count + 1
                    let config = ReleaseDroneConfiguration(
                        name: L10n.tFormat("Drone %d", index)
                    )
                    droneConfigurations.append(config)
                    assignDroneConfigurationIfNeeded(config.id)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(L10n.t("添加 Drone 配置"))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(
                        KnotTheme.Colors.nimbleModified.opacity(0.10),
                        in: Capsule(style: .continuous)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(KnotTheme.Colors.nimbleModified.opacity(0.32), lineWidth: 0.6)
                    )
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)

            if droneConfigurations.isEmpty {
                Text(L10n.t("尚未配置 Drone。添加配置后，可在发布流程中添加 Drone 构建、Promote 或等待标签构建节点并选择对应配置。"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 10) {
                    ForEach($droneConfigurations) { $config in
                        droneConfigCard($config)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
            }
        }
    }

    private func droneConfigCard(_ config: Binding<ReleaseDroneConfiguration>) -> some View {
        let id = config.wrappedValue.id
        let saved = droneTokenSaved[id] ?? false
        let message = droneTokenMessages[id] ?? ""
        let isError = droneTokenErrors[id] ?? false
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "paperplane.circle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                TextField("", text: config.name, prompt: Text(L10n.t("配置名称，例如 测试环境 / 生产")))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .knotFieldSurface()
                Button {
                    removeDroneConfiguration(id: id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(L10n.t("删除 Drone 配置"))
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            SettingsFieldRow(
                title: "Drone 地址",
                placeholder: "https://drone.example.com",
                text: config.serverURL
            )
            SettingsFieldRow(
                title: "Drone 仓库",
                placeholder: "owner/repo",
                text: config.repository
            )
            dronePromoteTargetsEditor(config: config)
            SettingsFieldRow(
                title: "Drone 令牌",
                placeholder: saved
                    ? L10n.t("已保存，输入新令牌可替换")
                    : "Drone Personal Access Token",
                text: droneTokenBinding(id: id),
                secure: true
            )
            HStack(spacing: 8) {
                Button(L10n.t("保存 Drone 令牌")) {
                    saveDroneToken(configID: id)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .compact))
                .disabled((droneTokenInputs[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if saved {
                    Button(L10n.t("移除 Drone 令牌")) {
                        removeDroneToken(configID: id)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            if !message.isEmpty {
                Text(verbatim: message)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(isError ? KnotTheme.Colors.nimbleNegative : .secondary)
                    .padding(.horizontal, 14)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleBackground.opacity(0.55),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
        )
    }

    private func dronePromoteTargetsEditor(config: Binding<ReleaseDroneConfiguration>) -> some View {
        let targets = config.wrappedValue.promoteTargets
        return HStack(alignment: .top, spacing: 12) {
            Text(L10n.t("Promote 目标"))
                .font(KnotTheme.Fonts.calloutSemibold)
                .frame(width: 70, alignment: .leading)
                .padding(.top, 5)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(targets.enumerated()), id: \.offset) { index, _ in
                    HStack(spacing: 6) {
                        TextField(
                            "",
                            text: Binding(
                                get: {
                                    config.wrappedValue.promoteTargets.indices.contains(index)
                                        ? config.wrappedValue.promoteTargets[index]
                                        : ""
                                },
                                set: { newValue in
                                    guard config.wrappedValue.promoteTargets.indices.contains(index) else { return }
                                    config.wrappedValue.promoteTargets[index] = newValue
                                }
                            ),
                            prompt: Text(verbatim: index == 0 ? "test" : "staging")
                        )
                        .knotFieldSurface()
                        .frame(maxWidth: 260)

                        if targets.count > 1 {
                            Button {
                                guard config.wrappedValue.promoteTargets.indices.contains(index) else { return }
                                config.wrappedValue.promoteTargets.remove(at: index)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 26)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(L10n.t("移除"))
                        }
                    }
                }
                Button {
                    config.wrappedValue.promoteTargets.append("")
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(L10n.t("添加目标"))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(
                        KnotTheme.Colors.nimbleModified.opacity(0.10),
                        in: Capsule(style: .continuous)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(KnotTheme.Colors.nimbleModified.opacity(0.32), lineWidth: 0.6)
                    )
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(L10n.t("添加目标"))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
    }

    // MARK: - Argo CD

    private var argoSection: some View {
        section("Argo CD 配置") {
            HStack(spacing: 8) {
                Text(verbatim: L10n.tFormat("已配置 %d 个 Argo CD 配置", argoCDConfigurations.count))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button {
                    let index = argoCDConfigurations.count + 1
                    let config = ReleaseArgoCDConfiguration(
                        name: L10n.tFormat("Argo CD %d", index)
                    )
                    argoCDConfigurations.append(config)
                    assignArgoCDConfigurationIfNeeded(config.id)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(L10n.t("添加 Argo CD 配置"))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(
                        KnotTheme.Colors.nimbleModified.opacity(0.10),
                        in: Capsule(style: .continuous)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(KnotTheme.Colors.nimbleModified.opacity(0.32), lineWidth: 0.6)
                    )
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)

            if argoCDConfigurations.isEmpty {
                Text(L10n.t("尚未配置 Argo CD。添加配置后，可在发布流程中添加 Argo CD 部署监控节点并选择对应配置。"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 10) {
                    ForEach($argoCDConfigurations) { $config in
                        argoConfigCard($config)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
            }
        }
    }

    private func argoConfigCard(_ config: Binding<ReleaseArgoCDConfiguration>) -> some View {
        let id = config.wrappedValue.id
        let saved = argoTokenSaved[id] ?? false
        let message = argoTokenMessages[id] ?? ""
        let isError = argoTokenErrors[id] ?? false
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "shippingbox.circle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(KnotTheme.Colors.nimblePositive)
                TextField("", text: config.name, prompt: Text(L10n.t("配置名称，例如 测试环境 / 生产")))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .knotFieldSurface()
                Button {
                    removeArgoCDConfiguration(id: id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(L10n.t("删除 Argo CD 配置"))
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            SettingsFieldRow(
                title: "Argo 地址",
                placeholder: "https://argo.example.com",
                text: config.serverURL
            )
            SettingsFieldRow(
                title: "应用名称",
                placeholder: "my-app",
                text: config.application
            )
            SettingsFieldRow(
                title: "容器名称",
                placeholder: "可选，例如 my-api",
                text: config.target
            )
            Text(verbatim: L10n.t("容器名称可填写容器、Pod 或工作负载名称关键字，匹配资源名称或镜像；留空时等待 Argo CD 应用整体同步且健康。"))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
                .fixedSize(horizontal: false, vertical: true)
            SettingsFieldRow(
                title: "访问令牌",
                placeholder: saved
                    ? L10n.t("已保存，输入新令牌可替换")
                    : "Argo CD Account Token",
                text: argoTokenBinding(id: id),
                secure: true
            )
            HStack(spacing: 8) {
                Button(L10n.t("保存 Argo 令牌")) {
                    saveArgoToken(configID: id)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.primary, size: .compact))
                .disabled((argoTokenInputs[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if saved {
                    Button(L10n.t("移除 Argo 令牌")) {
                        removeArgoToken(configID: id)
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            if !message.isEmpty {
                Text(verbatim: message)
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(isError ? KnotTheme.Colors.nimbleNegative : .secondary)
                    .padding(.horizontal, 14)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleBackground.opacity(0.55),
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleDivider, lineWidth: 0.6)
        )
    }

    // MARK: - Helpers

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
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .knotSettingsCardSurface()
        }
    }

    private func droneTokenBinding(id: UUID) -> Binding<String> {
        Binding(
            get: { droneTokenInputs[id] ?? "" },
            set: { droneTokenInputs[id] = $0 }
        )
    }

    private func argoTokenBinding(id: UUID) -> Binding<String> {
        Binding(
            get: { argoTokenInputs[id] ?? "" },
            set: { argoTokenInputs[id] = $0 }
        )
    }

    private func refreshTokenStates() async {
        let droneConfigs = droneConfigurations
        let argoConfigs = argoCDConfigurations
        let state = await Task.detached(priority: .utility) { () -> ([UUID: Bool], [UUID: Bool]) in
            var drone: [UUID: Bool] = [:]
            for config in droneConfigs {
                drone[config.id] = DroneCredentialStore.token(for: config) != nil
            }
            var argo: [UUID: Bool] = [:]
            for config in argoConfigs {
                argo[config.id] = ArgoCDCredentialStore.token(for: config) != nil
            }
            return (drone, argo)
        }.value
        droneTokenSaved = state.0
        argoTokenSaved = state.1
    }

    private func saveDroneToken(configID: UUID) {
        guard let config = droneConfigurations.first(where: { $0.id == configID }) else { return }
        let value = (droneTokenInputs[configID] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try DroneCredentialStore.save(token: value, for: config)
                }.value
                droneTokenInputs[configID] = ""
                droneTokenMessages[configID] = L10n.t("已保存 Drone 令牌到统一凭据库（按服务地址全局共享）。")
                droneTokenErrors[configID] = false
                await refreshTokenStates()
            } catch {
                droneTokenMessages[configID] = SecretRedactor.redact(error.localizedDescription)
                droneTokenErrors[configID] = true
            }
        }
    }

    private func removeDroneToken(configID: UUID) {
        guard let config = droneConfigurations.first(where: { $0.id == configID }) else { return }
        Task {
            await Task.detached(priority: .utility) {
                DroneCredentialStore.remove(for: config)
            }.value
            droneTokenInputs[configID] = ""
            droneTokenMessages[configID] = L10n.t("已移除该 Drone 服务地址共享的令牌。")
            droneTokenErrors[configID] = false
            await refreshTokenStates()
        }
    }

    private func saveArgoToken(configID: UUID) {
        guard let config = argoCDConfigurations.first(where: { $0.id == configID }) else { return }
        let value = (argoTokenInputs[configID] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try ArgoCDCredentialStore.save(token: value, for: config)
                }.value
                argoTokenInputs[configID] = ""
                argoTokenMessages[configID] = L10n.t("已保存 Argo CD 令牌到统一凭据库（按服务地址全局共享）。")
                argoTokenErrors[configID] = false
                await refreshTokenStates()
            } catch {
                argoTokenMessages[configID] = SecretRedactor.redact(error.localizedDescription)
                argoTokenErrors[configID] = true
            }
        }
    }

    private func removeArgoToken(configID: UUID) {
        guard let config = argoCDConfigurations.first(where: { $0.id == configID }) else { return }
        Task {
            await Task.detached(priority: .utility) {
                ArgoCDCredentialStore.remove(for: config)
            }.value
            argoTokenInputs[configID] = ""
            argoTokenMessages[configID] = L10n.t("已移除该 Argo CD 服务地址共享的令牌。")
            argoTokenErrors[configID] = false
            await refreshTokenStates()
        }
    }

    private func assignDroneConfigurationIfNeeded(_ id: UUID) {
        var testNodes = profile.testWorkflowNodes
        for index in testNodes.indices where testNodes[index].integrationID == nil {
            if testNodes[index].kind == .droneBuild || testNodes[index].kind == .dronePromote {
                testNodes[index].integrationID = id
            }
        }
        profile.testWorkflowNodes = testNodes
        for configIndex in profile.releaseConfigurations.indices {
            var nodes = profile.releaseConfigurations[configIndex].workflowNodes
            for index in nodes.indices where nodes[index].integrationID == nil {
                if nodes[index].kind == .waitVersionTagBuild {
                    nodes[index].integrationID = id
                }
            }
            profile.releaseConfigurations[configIndex].workflowNodes = nodes
        }
    }

    private func assignArgoCDConfigurationIfNeeded(_ id: UUID) {
        var testNodes = profile.testWorkflowNodes
        for index in testNodes.indices where testNodes[index].kind == .argocdDeploy
            && testNodes[index].integrationID == nil {
            testNodes[index].integrationID = id
        }
        profile.testWorkflowNodes = testNodes
    }

    private func removeDroneConfiguration(id: UUID) {
        droneConfigurations.removeAll { $0.id == id }
        var testNodes = profile.testWorkflowNodes
        for index in testNodes.indices where testNodes[index].integrationID == id {
            testNodes[index].integrationID = nil
        }
        profile.testWorkflowNodes = testNodes
        for configIndex in profile.releaseConfigurations.indices {
            var nodes = profile.releaseConfigurations[configIndex].workflowNodes
            for index in nodes.indices where nodes[index].integrationID == id {
                nodes[index].integrationID = nil
            }
            profile.releaseConfigurations[configIndex].workflowNodes = nodes
        }
        droneTokenInputs[id] = nil
        droneTokenSaved[id] = nil
        droneTokenMessages[id] = nil
        droneTokenErrors[id] = nil
        // 令牌按服务地址全局共享，删除项目内配置时保留共享令牌。
    }

    private func removeArgoCDConfiguration(id: UUID) {
        argoCDConfigurations.removeAll { $0.id == id }
        var testNodes = profile.testWorkflowNodes
        for index in testNodes.indices where testNodes[index].integrationID == id {
            testNodes[index].integrationID = nil
        }
        profile.testWorkflowNodes = testNodes
        argoTokenInputs[id] = nil
        argoTokenSaved[id] = nil
        argoTokenMessages[id] = nil
        argoTokenErrors[id] = nil
        // 令牌按服务地址全局共享，删除项目内配置时保留共享令牌。
    }
}
