import DesignSystem
import SwiftUI

/// 设置 → 评审分析：配置合并代码评审引用分析的并发工作线程数。
struct ReviewSettingsPane: View {
    @AppStorage(ReferenceAnalysisSettings.concurrencyKey)
    private var concurrency = ReferenceAnalysisSettings.defaultConcurrency

    private var normalizedBinding: Binding<Int> {
        Binding(
            get: { ReferenceAnalysisSettings.normalized(concurrency) },
            set: { concurrency = ReferenceAnalysisSettings.normalized($0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.t("合并评审引用分析"))
                    .font(KnotTheme.Fonts.calloutSemibold)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
                VStack(spacing: 8) {
                    SettingsInfoCard(
                        title: "并发线程数",
                        description: "引用拓扑图与修改方法引用树会并行执行 git grep、文件读取与语法解析；提高线程数可加快大型仓库的分析速度，同时占用更多 CPU 与 Git 子进程。"
                    )
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L10n.t("工作线程数"))
                                .font(KnotTheme.Fonts.calloutLargeSemibold)
                            Text(L10n.tFormat("当前设置：%d 个并发任务（范围 %d–%d）", normalizedBinding.wrappedValue, ReferenceAnalysisSettings.minimumConcurrency, ReferenceAnalysisSettings.maximumConcurrency))
                                .font(KnotTheme.Fonts.bodyLarge)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        HStack(spacing: 8) {
                            Button {
                                normalizedBinding.wrappedValue -= 1
                            } label: {
                                Image(systemName: "minus")
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                            .disabled(normalizedBinding.wrappedValue <= ReferenceAnalysisSettings.minimumConcurrency)
                            .help(L10n.t("减少线程数"))
                            Text(verbatim: "\(normalizedBinding.wrappedValue)")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .frame(width: 28)
                            Button {
                                normalizedBinding.wrappedValue += 1
                            } label: {
                                Image(systemName: "plus")
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                            .disabled(normalizedBinding.wrappedValue >= ReferenceAnalysisSettings.maximumConcurrency)
                            .help(L10n.t("增加线程数"))
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 32)
                        .background(
                            KnotTheme.Colors.nimbleControlFill,
                            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                        )
                    }
                    .padding(14)
                    .background(
                        KnotTheme.Colors.nimbleCardBackground,
                        in: RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
                    )
                    Text(L10n.t("设为 1 表示完全串行执行；修改会在下一次打开或重新分析时生效。"))
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                }
            }
        }
    }
}
