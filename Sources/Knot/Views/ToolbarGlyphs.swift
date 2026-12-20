import DesignSystem
import SwiftUI

/// Knot's hand-drawn icon set.
///
/// Nimble draws its chrome from a 24 pt vector asset family instead of SF
/// Symbols. Each glyph carries its own source stroke (branch+ 1.75, merge
/// 1.35); these Canvas paths reproduce those assets at 16 pt so toolbar,
/// sidebar and the staging list share one visual language.
///
/// All glyphs are template-like: they take an explicit `color` and never
/// hard-code a background, so they work on white, grey and selected rows.

private let glyphStroke = StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
private let nodeStroke = StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)

private func point(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat) -> CGPoint {
    CGPoint(x: x * scale, y: y * scale)
}

// MARK: - Window chrome

/// Screen with a filled left sidebar, Nimble's `tb.sidebar`.
struct SidebarToggleGlyph: View {
    var color: Color = .primary

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 16
            let frame = CGRect(x: 1.6 * s, y: 2.6 * s, width: 12.8 * s, height: 10.8 * s)
            context.stroke(
                Path(roundedRect: frame, cornerRadius: 2.4 * s),
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.3 * s, lineCap: .round, lineJoin: .round)
            )
            var divider = Path()
            divider.move(to: point(5.6, 2.6, s))
            divider.addLine(to: point(5.6, 13.4, s))
            context.stroke(divider, with: .color(color), style: StrokeStyle(lineWidth: 1.2 * s))

            let pane = Path(
                roundedRect: CGRect(x: 2.3 * s, y: 3.3 * s, width: 2.7 * s, height: 9.4 * s),
                cornerRadius: 1.1 * s
            )
            context.fill(pane, with: .color(color))
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

// MARK: - View switcher

/// History graph icon matching Nimble's `tb.history`: two stacked nodes on the
/// left, a plain centre lane, and a branch lane on the right that curves back
/// into the centre. This is the icon used by the History segment of the View
/// switcher, not a three-lane "server rack" glyph.
struct HistoryGraphGlyph: View {
    var color: Color = .primary

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 16
            var lanes = Path()

            // Left column: two rings joined by a short stem.
            lanes.move(to: point(3.2, 7.2, s))
            lanes.addLine(to: point(3.2, 10.9, s))

            // Centre trunk: a bare full-height line, kept clear of both columns.
            lanes.move(to: point(8.0, 1.8, s))
            lanes.addLine(to: point(8.0, 14.2, s))

            // Right column: the ring's tail bends toward the trunk but stops
            // short of it, exactly as Nimble's branch glyph does.
            lanes.move(to: point(12.8, 7.1, s))
            lanes.addCurve(
                to: point(10.3, 11.9, s),
                control1: point(12.8, 9.7, s),
                control2: point(11.6, 10.7, s)
            )

            context.stroke(
                lanes,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.15 * s, lineCap: .round, lineJoin: .round)
            )

            var rings = Path()
            for (x, y) in [(3.2, 4.8), (3.2, 12.8), (12.8, 4.8)] as [(CGFloat, CGFloat)] {
                rings.addEllipse(in: CGRect(
                    x: (x - 2.2) * s,
                    y: (y - 2.2) * s,
                    width: 4.4 * s,
                    height: 4.4 * s
                ))
            }
            context.stroke(
                rings,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.15 * s, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

// MARK: - Branch / merge

/// Branch stem with a plus: exact geometry from Nimble's `git.branch.plus.svg`
/// (24 pt canvas, 1.75 pt stroke). The source is vector, so the toolbar gets
/// the exact silhouette rather than an approximation.
struct BranchPlusGlyph: View {
    var color: Color = .primary

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 24
            let style = StrokeStyle(lineWidth: 1.75 * s, lineCap: .round, lineJoin: .round)

            // Stem: M6 3V15
            var stem = Path()
            stem.move(to: point(6, 3, s))
            stem.addLine(to: point(6, 15, s))
            context.stroke(stem, with: .color(color), style: style)

            // Branch: 15,6 -> 8.63604,8.63604 -> 6,15
            var branch = Path()
            branch.move(to: point(15, 6, s))
            branch.addCurve(
                to: point(8.63604, 8.63604, s),
                control1: point(12.6131, 6, s),
                control2: point(10.3239, 6.94821, s)
            )
            branch.addCurve(
                to: point(6, 15, s),
                control1: point(6.94821, 10.3239, s),
                control2: point(6, 12.6131, s)
            )
            context.stroke(branch, with: .color(color), style: style)

            // Rings: (18,6) and (6,18), both r=3.
            var rings = Path()
            for (x, y) in [(18.0, 6.0), (6.0, 18.0)] as [(CGFloat, CGFloat)] {
                rings.addEllipse(in: CGRect(
                    x: (x - 3) * s,
                    y: (y - 3) * s,
                    width: 6 * s,
                    height: 6 * s
                ))
            }
            context.stroke(rings, with: .color(color), style: style)

            // Plus: M18 15V21 and M21 18H15.
            var plus = Path()
            plus.move(to: point(18, 15, s))
            plus.addLine(to: point(18, 21, s))
            plus.move(to: point(21, 18, s))
            plus.addLine(to: point(15, 18, s))
            context.stroke(plus, with: .color(color), style: style)
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// Two left nodes joined by a vertical line plus a right node. The path comes
/// from Nimble's `git.merge.svg`; node radius and stroke weight are scaled to
/// match `BranchPlusGlyph`, so the two toolbar buttons read as one icon set.
struct BranchArrowGlyph: View {
    var color: Color = .primary

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 24
            let style = StrokeStyle(lineWidth: 1.75 * s, lineCap: .round, lineJoin: .round)

            // Three rings: (7,6), (7,18), (17,12), all r=3 — same diameter as
            // the rings in the Branch+ glyph.
            var nodes = Path()
            for (x, y) in [(7.0, 6.0), (7.0, 18.0), (17.0, 12.0)] as [(CGFloat, CGFloat)] {
                nodes.addEllipse(in: CGRect(
                    x: (x - 3) * s,
                    y: (y - 3) * s,
                    width: 6 * s,
                    height: 6 * s
                ))
            }
            context.stroke(nodes, with: .color(color), style: style)

            // Trunk: M7.02116 8.2793V15.4073
            var path = Path()
            path.move(to: point(7.02116, 8.2793, s))
            path.addLine(to: point(7.02116, 15.4073, s))

            // Branch from the right node back toward the trunk.
            path.move(to: point(14.4113, 12.0047, s))
            path.addLine(to: point(10.0193, 12.0048, s))
            path.addCurve(
                to: point(7.01818, 8.78001, s),
                control1: point(8.92158, 12.0048, s),
                control2: point(6.86182, 11.1254, s)
            )
            context.stroke(path, with: .color(color), style: style)
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// A branch outline used by sidebar rows that are not checked out.
struct BranchGlyph: View {
    var color: Color = .primary
    /// Stroke weight in the 24pt design space; callers thicken it slightly for
    /// emphasis (the checked-out branch uses a heavier green version).
    var weight: CGFloat = 1.75

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 24
            var path = Path()
            // Nimble `sym.git-branch`: branch arm from the lower-left node,
            // rounded onto the upper-right node, then the short head.
            path.move(to: point(7, 19, s))
            path.addLine(to: point(13, 19, s))
            path.addCurve(
                to: point(19, 13, s),
                control1: point(15.8284, 19, s),
                control2: point(17.2426, 19, s)
            )
            path.addCurve(
                to: point(19, 10, s),
                control1: point(19, 12.3995, s),
                control2: point(19, 11.4684, s)
            )
            path.move(to: point(19, 10, s))
            path.addCurve(
                to: point(21.5, 12.5, s),
                control1: point(19.7002, 10, s),
                control2: point(21.0085, 11.9943, s)
            )
            path.move(to: point(19, 10, s))
            path.addCurve(
                to: point(16.5, 12.5, s),
                control1: point(18.2998, 10, s),
                control2: point(16.9915, 11.9943, s)
            )
            path.move(to: point(5, 7, s))
            path.addLine(to: point(5, 17, s))
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: weight * s, lineCap: .round, lineJoin: .round)
            )

            var nodes = Path()
            for (x, y) in [(5.0, 5.0), (19.0, 5.0), (5.0, 19.0)] as [(CGFloat, CGFloat)] {
                nodes.addEllipse(in: CGRect(
                    x: (x - 2.0) * s,
                    y: (y - 2.0) * s,
                    width: 4.0 * s,
                    height: 4.0 * s
                ))
            }
            context.stroke(
                nodes,
                with: .color(color),
                style: StrokeStyle(lineWidth: weight * s, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

// MARK: - Sync actions

/// Double chevron down, Nimble's `tb.fetch`.
struct FetchGlyph: View {
    var color: Color = .primary

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 16
            var path = Path()
            path.move(to: point(3.2, 4.4, s))
            path.addLine(to: point(8.0, 7.8, s))
            path.addLine(to: point(12.8, 4.4, s))
            path.move(to: point(3.2, 8.8, s))
            path.addLine(to: point(8.0, 12.2, s))
            path.addLine(to: point(12.8, 8.8, s))
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.2 * s, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// Arrow down, Nimble's `tb.pull`.
struct PullGlyph: View {
    var color: Color = .primary

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 16
            arrowPath(context: &context, scale: s, up: false, color: color)
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// Arrow up, Nimble's `tb.push`.
struct PushGlyph: View {
    var color: Color = .primary

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 16
            arrowPath(context: &context, scale: s, up: true, color: color)
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

private func arrowPath(context: inout GraphicsContext, scale s: CGFloat, up: Bool, color: Color) {
    var path = Path()
    if up {
        path.move(to: point(8, 13.2, s))
        path.addLine(to: point(8, 3.2, s))
        path.move(to: point(4.2, 7.0, s))
        path.addLine(to: point(8, 3.2, s))
        path.addLine(to: point(11.8, 7.0, s))
    } else {
        path.move(to: point(8, 2.8, s))
        path.addLine(to: point(8, 12.8, s))
        path.move(to: point(4.2, 9.0, s))
        path.addLine(to: point(8, 12.8, s))
        path.addLine(to: point(11.8, 9.0, s))
    }
    context.stroke(
        path,
        with: .color(color),
        style: StrokeStyle(lineWidth: 1.2 * s, lineCap: .round, lineJoin: .round)
    )
}

// MARK: - Sidebar

/// Rounded folder outline, Nimble's `sym.folder-01`.
struct FolderGlyph: View {
    var color: Color = .primary

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 16
            var path = Path()
            path.move(to: point(1.9, 13.0, s))
            path.addLine(to: point(1.9, 3.6, s))
            path.addQuadCurve(to: point(3.4, 2.5, s), control: point(1.9, 2.5, s))
            path.addLine(to: point(5.9, 2.5, s))
            path.addQuadCurve(to: point(7.2, 3.4, s), control: point(6.7, 2.5, s))
            path.addLine(to: point(7.9, 4.6, s))
            path.addLine(to: point(13.7, 4.6, s))
            path.addQuadCurve(to: point(14.6, 5.6, s), control: point(14.4, 4.6, s))
            path.addLine(to: point(14.6, 12.4, s))
            path.addQuadCurve(to: point(13.4, 13.5, s), control: point(14.6, 13.5, s))
            path.addLine(to: point(2.6, 13.5, s))
            path.addQuadCurve(to: point(1.9, 13.0, s), control: point(2.0, 13.5, s))
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.15 * s, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// Filled open-folder glyph shown when a sidebar branch folder is expanded.
struct OpenFolderGlyph: View {
    var color: Color = .primary

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 16

            var back = Path()
            back.move(to: point(1.8, 13.0, s))
            back.addLine(to: point(1.8, 3.6, s))
            back.addQuadCurve(to: point(3.4, 2.5, s), control: point(1.8, 2.5, s))
            back.addLine(to: point(5.9, 2.5, s))
            back.addQuadCurve(to: point(7.2, 3.4, s), control: point(6.7, 2.5, s))
            back.addLine(to: point(7.9, 4.6, s))
            back.addLine(to: point(13.7, 4.6, s))
            back.addQuadCurve(to: point(14.6, 5.6, s), control: point(14.4, 4.6, s))
            back.addLine(to: point(14.6, 12.4, s))
            back.addQuadCurve(to: point(13.4, 13.5, s), control: point(14.6, 13.5, s))
            back.addLine(to: point(2.6, 13.5, s))
            back.addQuadCurve(to: point(1.8, 13.0, s), control: point(2.0, 13.5, s))
            back.closeSubpath()
            context.fill(back, with: .color(color.opacity(0.22)))

            var front = Path()
            front.move(to: point(1.8, 13.0, s))
            front.addLine(to: point(3.4, 7.2, s))
            front.addQuadCurve(to: point(4.6, 6.4, s), control: point(3.9, 6.4, s))
            front.addLine(to: point(14.9, 6.4, s))
            front.addQuadCurve(to: point(15.3, 7.3, s), control: point(15.2, 6.4, s))
            front.addLine(to: point(13.4, 13.5, s))
            front.addLine(to: point(2.6, 13.5, s))
            front.closeSubpath()
            context.fill(front, with: .color(color))
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// Scalloped ring used for branch rows, Nimble's seal outline.
struct BranchSealGlyph: View {
    var color: Color = .primary

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 16
            let center = point(8, 8, s)
            let lobes = 12
            var path = Path()
            for index in 0..<(lobes * 2) {
                let angle = (CGFloat(index) / CGFloat(lobes * 2)) * .pi * 2 - .pi / 2
                let radius = (index.isMultiple(of: 2) ? 5.7 : 4.7) * s
                let p = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
                if index == 0 {
                    path.move(to: p)
                } else {
                    path.addLine(to: p)
                }
            }
            path.closeSubpath()
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.2 * s, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

// MARK: - Controls

/// White check used inside the blue staging checkbox.
struct CheckGlyph: View {
    var color: Color = .white

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 16
            var path = Path()
            path.move(to: point(5.1, 8.2, s))
            path.addLine(to: point(7.3, 10.4, s))
            path.addLine(to: point(11.0, 6.2, s))
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.8 * s, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}


/// Plain plus used inside the blue “All” staging control.
struct PlusGlyph: View {
    var color: Color = .white

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 16
            var path = Path()
            path.move(to: point(8.0, 4.8, s))
            path.addLine(to: point(8.0, 11.2, s))
            path.move(to: point(4.8, 8.0, s))
            path.addLine(to: point(11.2, 8.0, s))
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.7 * s, lineCap: .round)
            )
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// White minus used inside the blue “All” staging control.
struct MinusGlyph: View {
    var color: Color = .white

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 16
            var path = Path()
            path.move(to: point(4.8, 8.0, s))
            path.addLine(to: point(11.2, 8.0, s))
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.7 * s, lineCap: .round)
            )
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// Shared toolbar geometry. Every interactive control uses the same square
/// footprint, and every capsule keeps an equal inset on all four sides.
enum ToolbarMetrics {
    static let buttonWidth: CGFloat = 34
    static let buttonHeight: CGFloat = 30
    static let buttonSpacing: CGFloat = 4
    static let groupPadding: CGFloat = 4
    static let groupSpacing: CGFloat = 10
}

/// Light capsule background grouping adjacent toolbar buttons, like Nimble's.
/// Tracks whether any button inside one toolbar capsule is being pressed, so
/// the whole group can answer a click with a single restrained effect instead
/// of each glyph animating on its own.
final class ToolbarGroupPressState: ObservableObject {
    @Published private(set) var pressedIDs: Set<String> = []

    var isPressed: Bool { !pressedIDs.isEmpty }

    func set(_ pressed: Bool, id: String) {
        if pressed {
            pressedIDs.insert(id)
        } else {
            pressedIDs.remove(id)
        }
    }
}

private struct ToolbarGroupPressKey: EnvironmentKey {
    static let defaultValue: ToolbarGroupPressState? = nil
}

extension EnvironmentValues {
    /// Set by `ToolbarGroupCapsule`; buttons inside report their press state to
    /// it. Nil outside a capsule, so standalone buttons simply skip the effect.
    var toolbarGroupPress: ToolbarGroupPressState? {
        get { self[ToolbarGroupPressKey.self] }
        set { self[ToolbarGroupPressKey.self] = newValue }
    }
}

/// Plain press feedback that also reports the state to the enclosing group.
struct PressReportingButtonStyle: ButtonStyle {
    var pressedOpacity: Double = 0.90
    let onPressChange: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? pressedOpacity : 1)
            .knotPressAnimation(configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                onPressChange(pressed)
            }
    }
}

struct ToolbarGroupCapsule<Content: View>: View {
    @ViewBuilder var content: Content
    @StateObject private var press = ToolbarGroupPressState()

    var body: some View {
        HStack(spacing: ToolbarMetrics.buttonSpacing) {
            content
        }
        .padding(ToolbarMetrics.groupPadding)
        .background(
            Capsule()
                .fill(press.isPressed ? KnotTheme.Colors.nimbleControlFill : KnotTheme.Colors.nimbleCardBackground)
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    press.isPressed ? KnotTheme.Colors.nimblePressedFill : KnotTheme.Colors.nimbleCardBorder,
                    lineWidth: 0.6
                )
        )
        .shadow(
            color: press.isPressed ? KnotTheme.Elevation.toolbarPressedShadow : KnotTheme.Elevation.toolbarShadow,
            radius: press.isPressed ? 0.5 : 1,
            y: 0.5
        )
        .scaleEffect(press.isPressed ? 0.985 : 1)
        .knotAnimation(KnotMotion.press, value: press.isPressed)
        .environment(\.toolbarGroupPress, press)
        #if DEBUG
        .onAppear {
            // UI review hook (KNOT_SNAPSHOT): freeze the pressed look.
            if DebugFlags.string("KNOT_PREVIEW_PRESS") == "1" {
                press.set(true, id: "preview")
            }
        }
        #endif
    }
}
