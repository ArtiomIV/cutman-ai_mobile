import SwiftUI

/// The regia is a rope of the ring, tied to the phone and to its computer.
enum RegiaRope: CaseIterable {
    /// Taut and green. When it gets there the signal runs along it three
    /// times, then it rests; already connected at first sight, it rests.
    case connected
    /// Slack and yellow, it vibrates.
    case searching
    /// Cut and grey, it hangs.
    case off
}

/// The button of the connections: phone, rope, regia.
struct RegiaIcon: View {
    let state: RegiaRope

    var body: some View {
        IconStack { RopeDrawing(state: state, art: .icon) }
    }
}

/// The large one at the top of «Connessioni»; wide, 320×92.
struct RegiaDrawing: View {
    let state: RegiaRope

    var body: some View {
        RopeDrawing(state: state, art: .large)
            .aspectRatio(RopeArt.large.grid.size, contentMode: .fit)
            .accessibilityHidden(true)
    }
}

private struct RopeDrawing: View {
    let state: RegiaRope
    let art: RopeArt
    @Environment(\.iconsMove) private var iconsMove
    @State private var hasJustConnected = false

    var body: some View {
        ZStack {
            IconLine(path: art.posts, width: art.postWidth, grid: art.grid)
            switch state {
            case .connected:
                IconLine(path: art.taut, width: art.ropeWidth, ink: Palette.green, grid: art.grid)
                if hasJustConnected, iconsMove {
                    LoopingLine(
                        line: IconLine(path: art.signal, width: art.signalWidth, ink: Palette.green, grid: art.grid),
                        motion: .run(distance: art.signalRun, passes: 3))
                }
            case .searching:
                LoopingLine(
                    line: IconLine(path: art.slack, width: art.ropeWidth, ink: Palette.yellow, grid: art.grid),
                    motion: .swing(to: art.slackUp))
            case .off:
                IconLine(path: art.cut, width: art.cutWidth, ink: Palette.muted, grid: art.grid)
            }
        }
        .onChange(of: state) { hasJustConnected = state == .connected && iconsMove }
        // Moving again later is not a new connection.
        .onChange(of: iconsMove) { hasJustConnected = false }
    }
}

/// The same scene in two sizes, each with its own proportions.
private struct RopeArt {
    let grid: IconGrid
    let posts: Path
    let postWidth: CGFloat
    let ropeWidth: CGFloat
    let taut: Path
    let slack: Path
    let slackUp: Path
    let cut: Path
    let cutWidth: CGFloat
    /// A dot halfway along the rope: the round ends of a very short line.
    let signal: Path
    let signalWidth: CGFloat
    let signalRun: CGFloat

    static let icon = RopeArt(
        grid: .icon,
        posts: .box(1.5, 6, 5, 12, corner: 1.6) + Path(svg: "M18 6.5h4.5v8H18zM20.2 14.5V18M18.4 18h3.8"),
        postWidth: IconLine.usualWidth,
        ropeWidth: 2,
        taut: Path(svg: "M7.5 11h9.5"),
        slack: Path(svg: "M7.5 11Q12.2 17 17 11"),
        slackUp: Path(svg: "M7.5 11Q12.2 5 17 11"),
        cut: Path(svg: "M7.5 11q.6 4.6 2.6 6.4M17 11q-.5 3.4-1.9 5"),
        cutWidth: IconLine.usualWidth,
        signal: Path(svg: "M12.25 11h.01"),
        signalWidth: 3,
        signalRun: 8.5)

    static let large = RopeArt(
        grid: IconGrid(size: CGSize(width: 320, height: 92)),
        posts: .box(22, 12, 36, 68, corner: 8) + .box(248, 16, 58, 42, corner: 5)
            + Path(svg: "M35 72h10M277 58v18M264 77h26"),
        postWidth: 2.5,
        ropeWidth: 3,
        taut: Path(svg: "M66 36h174"),
        slack: Path(svg: "M66 36Q153 68 240 36"),
        slackUp: Path(svg: "M66 36Q153 4 240 36"),
        cut: Path(svg: "M66 36q8 34 42 42M240 36q-6 26-32 36"),
        cutWidth: 3,
        signal: Path(svg: "M152 36h.01"),
        signalWidth: 10,
        signalRun: 164)
}
