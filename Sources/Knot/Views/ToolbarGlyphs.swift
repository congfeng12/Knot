import SwiftUI

/// Small custom glyphs used by the toolbar to match Nimble's icon shapes.
/// Nimble draws its Branch/Merge/History icons as tiny commit-graph glyphs
/// instead of stock SF Symbols; these paths approximate them at 16x16.

struct HistoryGraphGlyph: View {
    var color: Color = .primary
    var lineWidth: CGFloat = 1.5

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 16
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x * scale, y: y * scale)
            }
            var path = Path()
            // Left chain: two nodes connected vertically.
            path.addEllipse(in: CGRect(origin: point(3.6, 4.4), size: CGSize(width: 3.2 * scale, height: 3.2 * scale)))
            path.addEllipse(in: CGRect(origin: point(3.6, 11.6), size: CGSize(width: 3.2 * scale, height: 3.2 * scale)))
            path.move(to: point(5.2, 7.6))
            path.addLine(to: point(5.2, 11.6))
            // Branch into the right node.
            path.move(to: point(5.2, 12.9))
            path.addCurve(
                to: point(11.4, 9.2),
                control1: point(6.4, 15.0),
                control2: point(9.6, 11.8)
            )
            path.addEllipse(in: CGRect(origin: point(11.2, 7.6), size: CGSize(width: 3.2 * scale, height: 3.2 * scale)))
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            )
            // Nodes are filled with the background then stroked again for the ring look.
        }
        .frame(width: 16, height: 16)
    }
}

/// Y-shaped branch glyph: vertical stem splitting into two nodes.
private func branchStem(_ scale: CGFloat) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: 8 * scale, y: 14 * scale))
    path.addLine(to: CGPoint(x: 8 * scale, y: 9 * scale))
    path.addCurve(
        to: CGPoint(x: 4.2 * scale, y: 5.2 * scale),
        control1: CGPoint(x: 8 * scale, y: 7 * scale),
        control2: CGPoint(x: 6.2 * scale, y: 5.2 * scale)
    )
    path.move(to: CGPoint(x: 8 * scale, y: 9 * scale))
    path.addCurve(
        to: CGPoint(x: 11.8 * scale, y: 5.2 * scale),
        control1: CGPoint(x: 8 * scale, y: 7 * scale),
        control2: CGPoint(x: 9.8 * scale, y: 5.2 * scale)
    )
    return path
}

struct BranchPlusGlyph: View {
    var color: Color = .primary

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 16
            var path = branchStem(scale)
            // Plus at the lower-right of the stem.
            path.move(to: CGPoint(x: 12 * scale, y: 11 * scale))
            path.addLine(to: CGPoint(x: 12 * scale, y: 15 * scale))
            path.move(to: CGPoint(x: 10 * scale, y: 13 * scale))
            path.addLine(to: CGPoint(x: 14 * scale, y: 13 * scale))
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )
            // Hollow endpoints of the two branch tips.
            for point in [CGPoint(x: 4.2 * scale, y: 5.2 * scale), CGPoint(x: 11.8 * scale, y: 4.4 * scale)] {
                context.stroke(
                    Path(ellipseIn: CGRect(x: point.x - 1.6 * scale, y: point.y - 1.6 * scale,
                                           width: 3.2 * scale, height: 3.2 * scale)),
                    with: .color(color),
                    style: StrokeStyle(lineWidth: 1.3)
                )
            }
        }
        .frame(width: 16, height: 16)
    }
}

struct BranchArrowGlyph: View {
    var color: Color = .primary

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 16
            var path = branchStem(scale)
            // Third node to the right, connected from the stem junction.
            path.move(to: CGPoint(x: 8 * scale, y: 10.4 * scale))
            path.addCurve(
                to: CGPoint(x: 13.4 * scale, y: 9.2 * scale),
                control1: CGPoint(x: 9.8 * scale, y: 10.4 * scale),
                control2: CGPoint(x: 11.6 * scale, y: 9.2 * scale)
            )
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )
            for point in [CGPoint(x: 4.2 * scale, y: 5.2 * scale), CGPoint(x: 11.8 * scale, y: 4.4 * scale)] {
                context.stroke(
                    Path(ellipseIn: CGRect(x: point.x - 1.6 * scale, y: point.y - 1.6 * scale,
                                           width: 3.2 * scale, height: 3.2 * scale)),
                    with: .color(color),
                    style: StrokeStyle(lineWidth: 1.3)
                )
            }
            context.stroke(
                Path(ellipseIn: CGRect(x: 11.9 * scale, y: 7.7 * scale,
                                       width: 3.2 * scale, height: 3.2 * scale)),
                with: .color(color),
                style: StrokeStyle(lineWidth: 1.3)
            )
        }
        .frame(width: 16, height: 16)
    }
}

/// Light capsule background grouping adjacent toolbar buttons, like Nimble's.
struct ToolbarGroupCapsule<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 1) {
            content
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(Color.black.opacity(0.045), in: Capsule())
    }
}
