import DesignSystem
import Foundation
import PlatformKit
import SwiftUI

/// 设置 → Gitea：独立配置 Gitea 服务地址与 Access Token（与 GitHub 令牌分开保存）。
struct GiteaSettingsPane: View {
    @AppStorage(GiteaCredentialStore.serverURLKey)
    private var serverURL = ""

    @State private var accessToken = ""
    @State private var hasStoredToken = false
    @State private var message = ""
    @State private var messageIsError = false
    @State private var isVerifying = false
    @State private var login = GiteaCredentialStore.login ?? ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Gitea 账户") {
                SettingsInfoCard(
                    title: "Gitea Access Token",
                    description: "Gitea 与 GitHub 使用各自独立的 Access Token；Gitea 令牌保存在统一加密凭据库中（主密钥保存在本地应用支持目录的密钥文件中，读取时不弹出系统密码框），仅用于自建 Gitea 的 API 请求（创建合并请求、验证连接等）。所需权限：write:repository（创建合并请求）和 read:user（验证连接并读取账号名；缺少 read:user 时验证会返回 HTTP 403）。"
                )
                .overlay(alignment: .topLeading) {
                    if hasStoredToken {
                        SavedCredentialBadge()
                            .offset(x: -6, y: -9)
                    }
                }
                SettingsFieldRow(
                    title: "服务地址",
                    placeholder: "https://gitea.example.com",
                    text: $serverURL
                )
                SettingsFieldRow(
                    title: "Access Token",
                    placeholder: hasStoredToken
                        ? L10n.t("已保存，输入新令牌可替换")
                        : "Gitea Access Token",
                    text: $accessToken,
                    secure: true
                )
                HStack(spacing: 10) {
                    Button(L10n.t("保存 Gitea 令牌")) {
                        Task { await saveToken() }
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.primary))
                    .disabled(accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button(L10n.t("验证连接")) {
                        Task { await verifyToken() }
                    }
                    .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                    .disabled((!hasStoredToken && accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        || isVerifying)

                    if isVerifying {
                        ProgressView()
                            .controlSize(.small)
                    }

                    if hasStoredToken {
                        Button(L10n.t("移除 Gitea 令牌")) {
                            Task { await removeToken() }
                        }
                        .buttonStyle(KnotCapsuleButtonStyle(.secondary))
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)

                if hasStoredToken, !login.isEmpty {
                    SettingsInfoRow(title: "已连接账号", value: "@\(login)")
                }

                if !message.isEmpty {
                    Text(verbatim: message)
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(messageIsError ? KnotTheme.Colors.nimbleNegative : .secondary)
                        .padding(.horizontal, 14)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }

            section("使用说明") {
                SettingsInfoCard(
                    title: "Gitea API 鉴权",
                    description: "创建合并请求时，Gitea 仓库只读取此处的 Gitea Access Token，不会回退使用 GitHub 令牌；访问 GitHub 仓库仍使用此页 GitHub 标签页中的令牌。令牌不会写入仓库或 Git 配置。"
                )
            }
        }
        .task { await refreshStoredTokenState() }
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
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .knotSettingsCardSurface()
        }
    }

    private func refreshStoredTokenState() async {
        let state = await Task.detached(priority: .utility) {
            (token: GiteaCredentialStore.token() != nil, login: GiteaCredentialStore.login)
        }.value
        hasStoredToken = state.token
        if let storedLogin = state.login {
            login = storedLogin
        }
    }

    private func saveToken() async {
        let value = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        do {
            try await Task.detached(priority: .utility) {
                try GiteaCredentialStore.save(token: value)
            }.value
            accessToken = ""
            hasStoredToken = true
            message = L10n.t("已保存 Gitea Access Token 到统一凭据库。")
            messageIsError = false
        } catch {
            message = SecretRedactor.redact(error.localizedDescription)
            messageIsError = true
        }
    }

    private func verifyToken() async {
        let typed = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let token: String?
        if !typed.isEmpty {
            token = typed
        } else {
            token = await Task.detached(priority: .utility) {
                GiteaCredentialStore.token()
            }.value
        }
        guard let token, !token.isEmpty else {
            message = L10n.t("请先保存 Gitea Access Token。")
            messageIsError = true
            return
        }
        isVerifying = true
        defer { isVerifying = false }
        do {
            let account = try await GiteaAccountService.verify(
                token: token,
                serverURL: serverURL
            )
            GiteaCredentialStore.login = account.login
            login = account.login
            message = L10n.tFormat("已连接 Gitea 账号 @%@。", account.login)
            messageIsError = false
        } catch {
            message = SecretRedactor.redact(
                (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
            messageIsError = true
        }
    }

    private func removeToken() async {
        await Task.detached(priority: .utility) {
            GiteaCredentialStore.remove()
        }.value
        hasStoredToken = false
        accessToken = ""
        login = ""
        message = L10n.t("已移除 Gitea 令牌。")
        messageIsError = false
    }
}
