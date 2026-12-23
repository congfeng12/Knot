import SwiftUI

public extension KnotTheme {
    /// 统一圆角档位，避免继续扩散半像素/任意圆角。
    enum Radii {
        public static let micro: CGFloat = 4
        public static let row: CGFloat = 6
        public static let control: CGFloat = 8
        public static let card: CGFloat = 10
        public static let popover: CGFloat = 11
        public static let menu: CGFloat = 12
        public static let overlay: CGFloat = 14
    }

    enum Elevation {
        public static let overlayShadow = Color.black.opacity(0.22)
        public static let overlayRadius: CGFloat = 28
        public static let overlayY: CGFloat = 14
        public static let popupShadow = Color.black.opacity(0.16)
        public static let popupRadius: CGFloat = 14
        public static let popupY: CGFloat = 5
        public static let menuRadius: CGFloat = 12
        public static let menuY: CGFloat = 5
        public static let hoverCardShadow = Color.black.opacity(0.05)
        public static let hoverCardRadius: CGFloat = 5
        public static let hoverCardY: CGFloat = 2
        public static let selectionShadow = Color.black.opacity(0.08)
        public static let selectionRadius: CGFloat = 4
        public static let selectionY: CGFloat = 1
        public static let toolbarShadow = Color.black.opacity(0.035)
        public static let toolbarPressedShadow = Color.black.opacity(0.015)
    }
}

public extension KnotTheme.Colors {
    /// AI 智能协助强调色，深色模式使用更亮的同色系。
    static let aiAccentStart = adaptive(0x7350F2, 0x8E72FF)
    static let aiAccentEnd = adaptive(0x388CFA, 0x64B0FF)
    static let errorFill = nimbleNegative.opacity(0.06)
    static let errorBorder = nimbleNegative.opacity(0.22)
    static let sheetSurface = nimbleBackground
    static let popoverSurface = Color(nsColor: .windowBackgroundColor)
}

/// 统一 1pt 主题分割线，避免系统 Divider 与 nimbleDivider 混用。
public struct KnotDivider: View {
    public init() {}
    public var body: some View {
        Rectangle()
            .fill(KnotTheme.Colors.nimbleDivider)
            .frame(height: 1)
    }
}

/// 圆形关闭按钮，统一关闭/收起控件的图标、hover 与点击反馈。
public struct KnotCloseButton: View {
    let diameter: CGFloat
    let accessibilityLabel: String
    let action: () -> Void

    public init(
        diameter: CGFloat = 24,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) {
        self.diameter = diameter
        self.accessibilityLabel = accessibilityLabel
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: diameter >= 22 ? 9.5 : 8.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
        }
        .buttonStyle(KnotCircleButtonStyle(diameter: diameter))
        .accessibilityLabel(Text(accessibilityLabel))
    }
}

/// 统一错误卡片：负向色浅底、圆角、标题/消息和可选重试按钮。
public struct KnotErrorCard: View {
    let title: String?
    let message: String
    let systemImage: String
    let retryTitle: String?
    let onRetry: (() -> Void)?

    public init(
        title: String? = nil,
        message: String,
        systemImage: String = "exclamationmark.triangle.fill",
        retryTitle: String? = nil,
        onRetry: (() -> Void)? = nil
    ) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.retryTitle = retryTitle
        self.onRetry = onRetry
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: systemImage)
                    .font(KnotTheme.Fonts.calloutSemibold)
                    .foregroundStyle(KnotTheme.Colors.nimbleNegative)
                VStack(alignment: .leading, spacing: 3) {
                    if let title, !title.isEmpty {
                        Text(verbatim: title)
                            .font(KnotTheme.Fonts.calloutSemibold)
                            .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                    }
                    Text(verbatim: message)
                        .font(KnotTheme.Fonts.body)
                        .foregroundStyle(KnotTheme.Colors.nimbleTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }
            if let onRetry, let retryTitle, !retryTitle.isEmpty {
                Button(action: onRetry) {
                    Text(verbatim: retryTitle)
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            KnotTheme.Colors.nimbleNegative.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleNegative.opacity(0.22), lineWidth: 0.6)
        )
    }
}

public extension View {
    /// 四类详情浮层共用的卡片外观与入场动画。
    func knotDetailOverlayCard() -> some View {
        background(KnotTheme.Colors.nimbleBackground)
            .clipShape(RoundedRectangle(cornerRadius: KnotTheme.Radii.overlay, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.overlay, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.6)
            )
            .shadow(
                color: KnotTheme.Elevation.overlayShadow,
                radius: KnotTheme.Elevation.overlayRadius,
                y: KnotTheme.Elevation.overlayY
            )
    }

    func knotSheetSurface() -> some View {
        background(KnotTheme.Colors.sheetSurface)
    }

    func knotPopoverSurface() -> some View {
        background(.regularMaterial, in: RoundedRectangle(cornerRadius: KnotTheme.Radii.popover, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.popover, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.7)
            )
            .shadow(
                color: KnotTheme.Elevation.popupShadow,
                radius: KnotTheme.Elevation.popupRadius,
                y: KnotTheme.Elevation.popupY
            )
    }

    /// 全应用详情浮层的统一容器：固定顶部留白、遮罩、点击关闭、入场动画。
    func knotDetailOverlayFrame(height: CGFloat) -> some View {
        frame(height: height, alignment: .top)
            .clipped()
            .knotDetailOverlayCard()
            .padding(.top, KnotTheme.Metrics.detailOverlayTopInset)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
            .knotAnimation(KnotMotion.overlay, value: height)
    }

    /// 设置页单个分组内容块统一使用的卡片表面。
    func knotSettingsCardSurface() -> some View {
        background(
            KnotTheme.Colors.nimbleCardBackground,
            in: RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KnotTheme.Radii.card, style: .continuous)
                .strokeBorder(KnotTheme.Colors.nimbleCardBorder.opacity(0.45), lineWidth: 0.5)
        )
    }

    /// 设置页下拉菜单的统一 26pt 胶囊表面。
    func knotMenuControl() -> some View {
        padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                KnotTheme.Colors.nimbleHoverFill,
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
            )
    }

    /// 弹窗/设置输入框统一表面。
    func knotFieldSurface() -> some View {
        textFieldStyle(.plain)
            .font(KnotTheme.Fonts.callout)
            .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                KnotTheme.Colors.nimbleHoverFill,
                in: RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: KnotTheme.Radii.row, style: .continuous)
                    .strokeBorder(KnotTheme.Colors.nimbleCardBorder, lineWidth: 0.5)
            )
    }
}

/// 四类详情浮层共用的遮罩、卡片、入场/退场动画与 Esc 关闭容器。
public struct KnotDetailOverlayContainer<Content: View>: View {
    let height: CGFloat
    let onDismiss: () -> Void
    let content: Content

    public init(
        height: CGFloat,
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.height = height
        self.onDismiss = onDismiss
        self.content = content()
    }

    public var body: some View {
        ZStack(alignment: .top) {
            KnotTheme.Colors.nimbleScrim
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            content
                .frame(height: height, alignment: .top)
                .clipped()
                .knotDetailOverlayCard()
                .padding(.top, KnotTheme.Metrics.detailOverlayTopInset)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
                .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
        }
        .knotAnimation(KnotMotion.overlay, value: height)
        .accessibilityAddTraits(.isModal)
        .background(
            Button(action: onDismiss) {
                EmptyView()
            }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .accessibilityHidden(true)
        )
    }
}
