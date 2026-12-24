import SwiftUI

/// The two colours the approved icons have of their own: lighter than the
/// ones of `Palette`, to be read on a small line over the picture.
enum IconInk {
    static let yellow = Color(red: 0xF1 / 255, green: 0xCB / 255, blue: 0x55 / 255)
    static let green = Color(red: 0x5C / 255, green: 0xC9 / 255, blue: 0x8A / 255)
}

/// The sheet a drawing is made on; it scales with the frame, lines included.
struct IconGrid: Equatable {
    let size: CGSize

    static let icon = IconGrid(size: CGSize(width: 24, height: 24))

    func scale(in rect: CGRect) -> CGFloat {
        min(rect.width / size.width, rect.height / size.height)
    }

    func transform(in rect: CGRect) -> CGAffineTransform {
        let scale = scale(in: rect)
        return CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: rect.midX - size.width * scale / 2, ty: rect.midY - size.height * scale / 2)
    }
}

/// A line of a drawing, round at the ends. Without an ink it takes the
/// foreground style, as an SF Symbol does.
struct IconLine: View, Equatable {
    nonisolated static let usualWidth: CGFloat = 1.7

    let path: Path
    var width = usualWidth
    var ink: Color?
    var grid = IconGrid.icon

    var style: StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }

    var body: some View {
        IconArea(path: path.strokedPath(style), ink: ink, grid: grid)
    }
}

/// A filled part of a drawing.
struct IconArea: View {
    let path: Path
    var ink: Color?
    var grid = IconGrid.icon

    var body: some View {
        GridShape(path: path, grid: grid).fill(ink.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.foreground))
    }
}

private struct GridShape: Shape {
    let path: Path
    let grid: IconGrid

    func path(in rect: CGRect) -> Path {
        path.applying(grid.transform(in: rect))
    }
}

/// The parts of an icon one over the other, in a square. Hidden from
/// VoiceOver: the button around it has the name.
struct IconStack<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ZStack { content }
            .aspectRatio(1, contentMode: .fit)
            .accessibilityHidden(true)
    }
}

extension Path {
    static func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, corner: CGFloat) -> Path {
        Path(
            roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: corner, style: .circular)
    }

    static func circle(_ x: CGFloat, _ y: CGFloat, radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
    }

    static func + (one: Path, other: Path) -> Path {
        var sum = one
        sum.addPath(other)
        return sum
    }
}
