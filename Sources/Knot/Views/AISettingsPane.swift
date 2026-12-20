import DesignSystem
import Foundation
import PlatformKit
import SwiftUI

/// Settings pane for AI provider keys, the four assistance toggles and live
/// quota information. The quota block refreshes immediately on appear/key
/// change and then every five minutes while the pane is visible.
struct AISettingsPane: View {
    @AppStorage(AISettings.providerKey) private var providerRaw = AIProvider.openCodeGo.rawValue
    @AppStorage("settings.ai.mergeBranchAssist") private var mergeBranchAssist = false
    @AppStorage("settings.ai.mergePreviewAssist") private var mergePreviewAssist = false
    @AppStorage("settings.ai.branchDetailAssist") private var branchDetailAssist = false
    @AppStorage("settings.ai.commitDetailAssist") private var commitDetailAssist = false

    @State private var keyDraft = ""
    @State private var hasStoredKey = false
    @State private var keyStateGeneration = 0
    @State private var keyMessage = ""
    @State private var keyMessageIsError = false
    @State private var quotaPhase: QuotaPhase = .loading
    @State private var quotaRefreshToken = 0

    enum QuotaPhase {
        case loading
        case needsKey
        case openCode(OpenCodeUsageSnapshot)
        case deepSeek(DeepSeekBalanceSnapshot, DeepSeekTodayUsage)
        case failure(String)
    }

    private static let quotaRefreshInterval: UInt64 = 300 * 1_000_000_000

    private var provider: AIProvider {
        AIProvider(rawValue: providerRaw) ?? .openCodeGo
    }

    private var quotaTaskKey: String {
        "\(providerRaw)|\(hasStoredKey ? "1" : "0")|\(quotaRefreshToken)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("AI 服务商") {
                AIProviderPickerRow(providerRaw: $providerRaw)
            }

            settingsSection("API Key") {
                SettingsInfoCard(
                    title: "绑定 AI API Key",
                    description: "当前支持 OpenCode GO 与 DeepSeek 官方。密钥保存在 macOS 钥匙串中，只在调用智能协助时发送给对应服务商。"
                )

                SettingsFieldRow(
                    title: "API Key",
                    placeholder: hasStoredKey ? L10n.t("已保存，输入新 Key 可替换") : provider.keyPlaceholder,
                    text: $keyDraft,
                    secure: true
                )

                HStack(spacing: 10) {
                    Button(L10n.t("保存 Key")) {
                        Task { await saveKey() }
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.primary))
                    .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if hasStoredKey {
                        Button(L10n.t("移除 Key")) {
                            Task { await removeKey() }
                        }
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary))

                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(KnotTheme.Fonts.small)
                            Text(L10n.t("已绑定"))
                                .font(KnotTheme.Fonts.bodyMedium)
                        }
                        .foregroundStyle(KnotTheme.Colors.nimblePositive)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)

                Text(L10n.t(providerHintKey))
                    .font(KnotTheme.Fonts.small)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 14)
                    .fixedSize(horizontal: false, vertical: true)

                if !keyMessage.isEmpty {
                    Text(verbatim: keyMessage)
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(
                            keyMessageIsError
                                ? KnotTheme.Colors.nimbleNegative
                                : Color.secondary
                        )
                        .padding(.horizontal, 14)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            settingsSection("额度") {
                AIQuotaCard(
                    provider: provider,
                    phase: quotaPhase,
                    onRefresh: { quotaRefreshToken &+= 1 }
                )
            }

            settingsSection("智能协助") {
                SettingsCard(
                    "合并分支智能协助",
                    description: "在合并分支弹窗中提供 AI 风险检查、变更摘要与测试建议。",
                    isOn: $mergeBranchAssist
                )
                SettingsCard(
                    "合并预览智能协助",
                    description: "在合并代码评审预览中生成 AI 评审结论与风险提示。",
                    isOn: $mergePreviewAssist
                )
                SettingsCard(
                    "分支详情智能协助",
                    description: "在分支详情弹窗中生成 AI 分支解读与下一步建议。",
                    isOn: $branchDetailAssist
                )
                SettingsCard(
                    "提交详情智能协助",
                    description: "在提交详情弹窗中生成 AI 提交总结与风险提示。",
                    isOn: $commitDetailAssist
                )
            }
        }
        .onAppear {
            Task { await loadStoredKeyState() }
            AIAssistAvailability.shared.refresh()
        }
        .onChange(of: providerRaw) { _, _ in
            keyDraft = ""
            keyMessage = ""
            Task { await loadStoredKeyState() }
            AIAssistAvailability.shared.refresh()
            quotaRefreshToken &+= 1
        }
        .task(id: quotaTaskKey) {
            await quotaLoop()
        }
    }

    // MARK: - Layout helpers

    private func settingsSection<Content: View>(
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

    private var providerHintKey: String {
        switch provider {
        case .openCodeGo:
            return "OpenCode GO 使用 OpenCode Console 的个人 API Key（oc_sk_…），需要有效的 Go 订阅。"
        case .deepSeek:
            return "DeepSeek 官方使用开放平台创建的 API Key（sk-…），默认模型为 deepseek-flash。"
        }
    }

    // MARK: - Key actions

    private func loadStoredKeyState() async {
        let currentProvider = provider
        keyStateGeneration &+= 1
        let generation = keyStateGeneration
        keyMessage = ""
        keyMessageIsError = false
        do {
            let key = try await Task.detached(priority: .utility) {
                try AISettings.keyStore.readKey(for: currentProvider)
            }.value
            guard currentProvider == provider, generation == keyStateGeneration else { return }
            hasStoredKey = key != nil
        } catch {
            guard currentProvider == provider, generation == keyStateGeneration else { return }
            hasStoredKey = false
            keyMessage = SecretRedactor.redact(error.localizedDescription)
            keyMessageIsError = true
        }
    }

    private func saveKey() async {
        let value = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let currentProvider = provider
        do {
            try await Task.detached(priority: .utility) {
                try AISettings.keyStore.save(value, for: currentProvider)
            }.value
            guard currentProvider == provider else { return }
            keyStateGeneration &+= 1
            keyDraft = ""
            hasStoredKey = true
            keyMessage = L10n.t("已保存 API Key 到钥匙串。")
            keyMessageIsError = false
            AIAssistAvailability.shared.refresh()
            quotaRefreshToken &+= 1
        } catch {
            guard currentProvider == provider else { return }
            keyMessage = SecretRedactor.redact(error.localizedDescription)
            keyMessageIsError = true
        }
    }

    private func removeKey() async {
        let currentProvider = provider
        do {
            try await Task.detached(priority: .utility) {
                try AISettings.keyStore.removeKey(for: currentProvider)
            }.value
        } catch {
            guard currentProvider == provider else { return }
            keyMessage = SecretRedactor.redact(error.localizedDescription)
            keyMessageIsError = true
            return
        }
        guard currentProvider == provider else { return }
        keyStateGeneration &+= 1
        keyDraft = ""
        hasStoredKey = false
        keyMessage = L10n.t("已移除 API Key。")
        keyMessageIsError = false
        AIAssistAvailability.shared.refresh()
        quotaPhase = .needsKey
        quotaRefreshToken &+= 1
    }

    // MARK: - Quota refresh

    /// Refreshes quota immediately and then every five minutes until the pane
    /// disappears or the provider/key changes (which cancels this task).
    private func quotaLoop() async {
        await refreshQuota(showLoading: true)
        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: Self.quotaRefreshInterval)
            } catch {
                break
            }
            guard !Task.isCancelled else { break }
            await refreshQuota(showLoading: false)
        }
    }

    private func refreshQuota(showLoading: Bool) async {
        let currentProvider = provider
        let token = quotaRefreshToken
        // Keychain and ledger reads happen off the main actor; a save/remove
        // increments quotaRefreshToken so stale responses are discarded.
        let key = await Task.detached(priority: .utility) {
            AISettings.apiKey(for: currentProvider)
        }.value
        guard token == quotaRefreshToken, provider == currentProvider else { return }
        guard let key else {
            quotaPhase = .needsKey
            return
        }
        if showLoading {
            quotaPhase = .loading
        }
        do {
            switch currentProvider {
            case .openCodeGo:
                let usage = try await AIClient.fetchOpenCodeUsage(apiKey: key)
                guard !Task.isCancelled,
                      token == quotaRefreshToken,
                      provider == currentProvider else { return }
                quotaPhase = .openCode(usage)
            case .deepSeek:
                let balance = try await AIClient.fetchDeepSeekBalance(apiKey: key)
                guard !Task.isCancelled,
                      token == quotaRefreshToken,
                      provider == currentProvider else { return }
                let today = await Task.detached(priority: .utility) {
                    DeepSeekUsageLedger().today()
                }.value
                guard !Task.isCancelled,
                      token == quotaRefreshToken,
                      provider == currentProvider else { return }
                quotaPhase = .deepSeek(balance, today)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled,
                  token == quotaRefreshToken,
                  provider == currentProvider else { return }
            quotaPhase = .failure(SecretRedactor.redact(error.localizedDescription))
        }
    }
}

// MARK: - Provider picker

private struct AIProviderPickerRow: View {
    @Binding var providerRaw: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("AI 服务商")
                    .font(KnotTheme.Fonts.calloutLargeSemibold)
                Text("选择用于智能协助与额度查询的服务商。")
                    .font(KnotTheme.Fonts.bodyLarge)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            HStack(spacing: 2) {
                ForEach(AIProvider.allCases) { option in
                    segment(option)
                }
            }
            .padding(2)
            .background(Capsule().fill(KnotTheme.Colors.nimbleControlFill))
        }
        .padding(14)
        .background(
            KnotTheme.Colors.nimbleCardBackground,
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
        )
    }

    private func segment(_ option: AIProvider) -> some View {
        let selected = providerRaw == option.rawValue
        return Button {
            providerRaw = option.rawValue
        } label: {
            Text(verbatim: option.displayName)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected
                    ? KnotTheme.Colors.nimbleTextPrimary
                    : KnotTheme.Colors.nimbleTextSecondary)
                .padding(.horizontal, 11)
                .frame(height: 24)
                .background(
                    Capsule().fill(selected ? KnotTheme.Colors.nimbleCardBackground : Color.clear)
                )
                .overlay(
                    Capsule().strokeBorder(
                        selected ? KnotTheme.Colors.nimbleCardBorder : Color.clear,
                        lineWidth: 0.5
                    )
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Quota card

private struct AIQuotaCard: View {
    let provider: AIProvider
    let phase: AISettingsPane.QuotaPhase
    let onRefresh: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "gauge.with.needle")
                        .font(KnotTheme.Fonts.bodyLargeSemibold)
                        .foregroundStyle(KnotTheme.Colors.nimbleModified)
                    Text(verbatim: provider.displayName)
                        .font(KnotTheme.Fonts.bodyLargeSemibold)
                    Text(L10n.t("每 5 分钟自动刷新"))
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 8)
                    Button {
                        onRefresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(KnotTheme.Fonts.smallSemibold)
                            .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                            .frame(width: 22, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                                    .fill(KnotTheme.Colors.nimbleControlFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(L10n.t("立即刷新额度"))
                }

                content(now: context.date)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                KnotTheme.Colors.nimbleCardBackground,
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
            )
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        switch phase {
        case .loading:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.t("正在查询额度…"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        case .needsKey:
            Text(L10n.t("绑定 API Key 后显示额度信息"))
                .font(KnotTheme.Fonts.body)
                .foregroundStyle(.secondary)
        case .failure(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("额度查询失败"))
                    .font(KnotTheme.Fonts.bodyLargeSemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                Text(verbatim: message)
                    .font(KnotTheme.Fonts.small)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        case .openCode(let usage):
            VStack(alignment: .leading, spacing: 12) {
                AIQuotaMeterRow(
                    title: L10n.t("5 小时额度"),
                    window: usage.rolling,
                    now: now
                )
                AIQuotaMeterRow(
                    title: L10n.t("周额度"),
                    window: usage.weekly,
                    now: now
                )
                AIQuotaMeterRow(
                    title: L10n.t("月额度"),
                    window: usage.monthly,
                    now: now
                )
            }
        case .deepSeek(let balance, let today):
            deepSeekContent(balance: balance, today: today)
        }
    }

    @ViewBuilder
    private func deepSeekContent(
        balance: DeepSeekBalanceSnapshot,
        today: DeepSeekTodayUsage
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L10n.t("剩余费用"))
                    .font(KnotTheme.Fonts.bodyLargeSemibold)
                Spacer(minLength: 8)
                if !balance.isAvailable {
                    Text(L10n.t("余额不足"))
                        .font(KnotTheme.Fonts.microSemibold)
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .padding(.horizontal, 6)
                        .frame(height: 17)
                        .background(KnotTheme.Colors.nimbleNegative.opacity(0.11), in: Capsule())
                }
            }

            if balance.balances.isEmpty {
                Text(verbatim: "—")
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(balance.balances.enumerated()), id: \.offset) { _, info in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: money(info.totalBalance, currency: info.currency))
                            .font(.system(size: 22, weight: .semibold, design: .rounded))
                            .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text(verbatim: info.currency)
                            .font(KnotTheme.Fonts.footnoteMedium)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text(verbatim: L10n.tFormat(
                            "赠送 %@ · 充值 %@",
                            money(info.grantedBalance, currency: info.currency),
                            money(info.toppedUpBalance, currency: info.currency)
                        ))
                        .font(KnotTheme.Fonts.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    }
                }
            }

            HStack(spacing: 8) {
                metricCard(
                    title: L10n.t("今日消耗费用"),
                    value: "≈ " + money(today.costCNY, currency: "CNY"),
                    subtitle: L10n.t("按公开单价估算")
                )
                metricCard(
                    title: L10n.t("今日消耗 token 量"),
                    value: tokenString(today.totalTokens),
                    subtitle: L10n.tFormat("%d 次请求", today.requests)
                )
            }

            Text(L10n.t("仅统计 Knot 发起的 DeepSeek 请求；费用按高峰/空闲时段单价估算，未考虑法定节假日。"))
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func metricCard(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(KnotTheme.Fonts.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(verbatim: subtitle)
                .font(KnotTheme.Fonts.micro)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleControlFill.opacity(0.7),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
    }

    private func money(_ value: Decimal, currency: String) -> String {
        let symbol: String
        switch currency.uppercased() {
        case "CNY", "RMB": symbol = "¥"
        case "USD": symbol = "$"
        default: symbol = currency.uppercased() + " "
        }
        let number = NSDecimalNumber(decimal: value).doubleValue
        let magnitude = abs(number)
        let digits = magnitude == 0 ? 2 : (magnitude < 0.01 ? 4 : 2)
        return symbol + String(format: "%.\(digits)f", number)
    }

    private func tokenString(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

private struct AIQuotaMeterRow: View {
    let title: String
    let window: AIQuotaWindow
    let now: Date

    private var tint: Color {
        if window.isRateLimited || window.percent >= 90 {
            return KnotTheme.Colors.nimbleNegative
        }
        if window.percent >= 70 {
            return KnotTheme.Colors.nimbleGroupOrange
        }
        return KnotTheme.Colors.nimbleModified
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Text(verbatim: title)
                    .font(KnotTheme.Fonts.bodyLargeSemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                if window.isRateLimited {
                    Text(L10n.t("已达上限"))
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                        .padding(.horizontal, 5)
                        .frame(height: 15)
                        .background(KnotTheme.Colors.nimbleNegative.opacity(0.11), in: Capsule())
                }
                Spacer(minLength: 8)
                Text(verbatim: L10n.tFormat("已消耗 %d%%", window.percent))
                    .font(KnotTheme.Fonts.bodyLargeSemiboldMono)
                    .foregroundStyle(tint)
            }

            AIQuotaProgressBar(fraction: window.consumedFraction, tint: tint)

            Text(verbatim: remainingText(window.resetsAt, now: now))
                .font(KnotTheme.Fonts.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func remainingText(_ resetsAt: Date?, now: Date) -> String {
        guard let resetsAt else { return L10n.t("重置时间未知") }
        let seconds = resetsAt.timeIntervalSince(now)
        if seconds <= 0 { return L10n.t("剩余刷新时间：即将重置") }
        let totalMinutes = Int(ceil(seconds / 60))
        let days = totalMinutes / 1440
        let hours = (totalMinutes % 1440) / 60
        let minutes = totalMinutes % 60
        let remaining: String
        if days > 0 {
            remaining = L10n.tFormat("%d 天 %d 小时", days, hours)
        } else if hours > 0 {
            remaining = L10n.tFormat("%d 小时 %d 分钟", hours, minutes)
        } else {
            remaining = L10n.tFormat("%d 分钟", max(minutes, 1))
        }
        return L10n.tFormat("剩余刷新时间：%@", remaining)
    }
}

private struct AIQuotaProgressBar: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 0)
            let clamped = min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(KnotTheme.Colors.nimbleHoverFill)
                Capsule()
                    .fill(tint)
                    .frame(width: max(clamped > 0 ? 4 : 0, width * CGFloat(clamped)))
            }
            .frame(height: 6)
        }
        .frame(height: 6)
        .knotAnimation(KnotMotion.progress, value: fraction)
        .accessibilityHidden(true)
    }
}
