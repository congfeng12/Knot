import SwiftUI

/// One option in a `KnotSegmentedControl`.
public struct KnotSegmentedOption<Value: Hashable>: Identifiable {
    public let value: Value
    public let title: String?
    public let systemImage: String?
    public let help: String
    public var id: Value { value }

    public init(
        value: Value,
        title: String? = nil,
        systemImage: String? = nil,
        help: String? = nil
    ) {
        self.value = value
        self.title = title
        self.systemImage = systemImage
        self.help = help ?? title ?? systemImage ?? ""
    }
}

/// Unified capsule segmented control matching the Welcome page view switcher
/// and Settings pills: a soft control track with a raised, bordered selected
/// segment. Supports icon-only, text-only and icon+text options.
public struct KnotSegmentedControl<Value: Hashable>: View {
    let options: [KnotSegmentedOption<Value>]
    @Binding var selection: Value
    var fontSize: CGFloat
    var horizontalPadding: CGFloat
    var iconOnlyWidth: CGFloat
    var height: CGFloat

    public init(
        options: [KnotSegmentedOption<Value>],
        selection: Binding<Value>,
        fontSize: CGFloat = 11.5,
        horizontalPadding: CGFloat = 10,
        iconOnlyWidth: CGFloat = 30,
        height: CGFloat = 24
    ) {
        self.options = options
        self._selection = selection
        self.fontSize = fontSize
        self.horizontalPadding = horizontalPadding
        self.iconOnlyWidth = iconOnlyWidth
        self.height = height
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                segment(option)
            }
        }
        .padding(2)
        .background(Capsule().fill(KnotTheme.Colors.nimbleControlFill))
    }

    private func segment(_ option: KnotSegmentedOption<Value>) -> some View {
        let selected = selection == option.value
        let iconOnly = option.title == nil
        return Button {
            KnotMotion.withMotion(KnotMotion.quick) {
                selection = option.value
            }
        } label: {
            HStack(spacing: 4) {
                if let systemImage = option.systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: fontSize, weight: selected ? .semibold : .medium))
                }
                if let title = option.title {
                    Text(verbatim: title)
                        .font(.system(size: fontSize, weight: selected ? .semibold : .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(selected
                ? KnotTheme.Colors.nimbleTextPrimary
                : KnotTheme.Colors.nimbleTextSecondary)
            .padding(.horizontal, iconOnly ? 0 : horizontalPadding)
            .frame(width: iconOnly ? iconOnlyWidth : nil, height: height)
            .background(
                Capsule().fill(selected ? KnotTheme.Colors.nimbleCardBackground : Color.clear)
            )
            .overlay(
                Capsule().strokeBorder(
                    selected ? KnotTheme.Colors.nimbleCardBorder : Color.clear,
                    lineWidth: 0.5
                )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(option.help)
        .accessibilityLabel(Text(verbatim: option.help))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
