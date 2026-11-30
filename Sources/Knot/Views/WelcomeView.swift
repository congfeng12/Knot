import SwiftUI

struct WelcomeView: View {
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(nsColor: .windowBackgroundColor), Color(nsColor: .underPageBackgroundColor)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer(minLength: 40)

                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(LinearGradient(
                        colors: [Color.accentColor, Color.accentColor.opacity(0.55)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    .padding(.bottom, 14)

                Text("Knot")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                Text("原生、快速、开源的 macOS Git 客户端")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                    .padding(.bottom, 26)

                HStack(spacing: 12) {
                    primaryButton(title: "打开仓库", systemImage: "folder") {
                        appModel.chooseRepository()
                    }
                    secondaryButton(title: "克隆仓库", systemImage: "square.and.arrow.down") {
                        appModel.showCloneSheet = true
                    }
                    secondaryButton(title: "初始化仓库", systemImage: "plus.rectangle.on.folder") {
                        appModel.chooseNewRepositoryLocation()
                    }
                }

                Spacer(minLength: 26)

                if !appModel.recentRepositories.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("最近打开")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)

                        VStack(spacing: 2) {
                            ForEach(appModel.recentRepositories, id: \.self) { url in
                                recentRow(url)
                            }
                        }
                    }
                    .frame(maxWidth: 520)
                }

                Spacer(minLength: 30)

                HStack(spacing: 6) {
                    Image(systemName: "terminal")
                    Text(appModel.gitExecutablePath)
                    if !appModel.gitVersion.isEmpty {
                        Text("· \(appModel.gitVersion)")
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 16)
            }
            .padding(.horizontal, 40)
        }
    }

    private func recentRow(_ url: URL) -> some View {
        Button {
            Task { await appModel.openRepository(at: url) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder.fill")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 13))
                VStack(alignment: .leading, spacing: 1) {
                    Text(url.lastPathComponent)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                    Text(url.deletingLastPathComponent().path)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.quaternary)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
        .contextMenu {
            Button("从列表移除") { appModel.removeRecent(url) }
        }
    }

    private func primaryButton(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12.5, weight: .medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }

    private func secondaryButton(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12.5))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }
}
