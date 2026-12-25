import SwiftUI

/// Three filters one over the other, in the colours of the LUT in use.
struct LUTIcon: View {
    let colors: LUTColors

    var body: some View {
        IconStack {
            ZStack {
                filter(12, 8.6, colors.first)
                filter(8.6, 14.6, colors.second)
                filter(15.4, 14.6, colors.third)
            }
            .iconAnimation(.easeInOut(duration: 0.25), value: colors)
            .iconNudge(on: colors, scale: 1.14)
        }
    }

    private func filter(_ x: CGFloat, _ y: CGFloat, _ color: Color) -> some View {
        let circle = Path.circle(x, y, radius: 5.1)
        return ZStack {
            IconArea(path: circle, ink: color.opacity(0.55))
            IconLine(path: circle)
        }
    }
}

/// Three sliders at the values in use, from 0 (lowest) to 1 (highest) as
/// `ManualLimits` places them; `nil` is «Auto», in the middle.
struct ProIcon: View {
    var iso: Double?
    var shutter: Double?
    var kelvin: Double?

    var body: some View {
        IconStack {
            IconLine(path: Self.rails)
            knob(x: 6, at: iso)
            knob(x: 12, at: shutter)
            knob(x: 18, at: kelvin)
        }
    }

    private static let rails = Path(svg: "M6 3.5v17M12 3.5v17M18 3.5v17")

    private func knob(x: CGFloat, at position: Double?) -> some View {
        let box = Path.box(x - 2.6, 10, 5.2, 4, corner: 1.4)
        return ZStack {
            IconArea(path: box, ink: Palette.background)
            IconLine(path: box, width: 2)
        }
        .gridShift(y: 5 - 10 * min(max(position ?? 0.5, 0), 1))
        .iconAnimation(.easeOut(duration: 0.25), value: position)
    }
}

/// Two cards; the front one moves when another preset is in use.
struct PresetIcon<Selection: Equatable>: View {
    let selection: Selection

    var body: some View {
        IconStack {
            IconLine(path: Path(svg: "M8 4h10a2 2 0 0 1 2 2v9"))
            IconLine(path: .box(3.5, 7.5, 13, 13, corner: 2.2) + Path(svg: "M7.4 12.2h5.2M7.4 15.8h3"))
                .iconNudge(on: selection, shift: CGSize(width: 2, height: -2))
        }
    }
}

/// An eye: yellow and wide open when at least one aid is on.
struct AidsIcon: View {
    let isOn: Bool

    var body: some View {
        IconStack {
            IconLine(path: Self.lids, ink: ink)
            IconLine(path: .circle(12, 12, radius: 2.9), ink: ink)
                .scaleEffect(isOn ? 1.14 : 1)
        }
        .iconAnimation(.easeOut(duration: 0.25), value: isOn)
    }

    private var ink: Color? { isOn ? Palette.yellow : nil }
    private static let lids = Path(
        svg: "M2.5 12S6 5.8 12 5.8 21.5 12 21.5 12 18 18.2 12 18.2 2.5 12 2.5 12z")
}

/// «Libero»: the corners open when everything is out of the way.
struct ClearViewIcon: View {
    let isClear: Bool

    var body: some View {
        IconStack {
            IconLine(path: Self.corners)
                .scaleEffect(isClear ? 1.14 : 1)
                .iconAnimation(.easeOut(duration: 0.25), value: isClear)
        }
    }

    private static let corners = Path(
        svg: "M4 9V5.5A1.5 1.5 0 0 1 5.5 4H9M15 4h3.5A1.5 1.5 0 0 1 20 5.5V9M20 15v3.5a1.5 1.5 0 0 1-1.5 1.5H15"
            // not translated: a drawing
            + "M9 20H5.5A1.5 1.5 0 0 1 4 18.5V15")
}

/// A phone lying down: askew when off, it stops shaking when on.
struct StabilizationIcon: View {
    let isOn: Bool

    var body: some View {
        IconStack {
            IconLine(path: Path(svg: "M3.5 9.5v5M20.5 9.5v5"))
            IconLine(path: .box(6.5, 8, 11, 8, corner: 1.6))
                .rotationEffect(.degrees(isOn ? 0 : -9))
                .iconAnimation(.spring(duration: 0.5, bounce: 0.6), value: isOn)
        }
    }
}

struct LockIcon: View {
    let isLocked: Bool

    var body: some View {
        IconStack {
            IconLine(path: .box(5, 10.5, 14, 10, corner: 2.2))
            IconLine(path: Path(svg: "M8 10.5V7.5a4 4 0 0 1 8 0v\(isLocked ? 3 : -1)"))
        }
    }
}
