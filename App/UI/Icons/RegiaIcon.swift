import CutmanAppModel
import SwiftUI

/// The phone and the regia, as the two drawings tell it (T1).
enum RegiaLink: Hashable {
    case off
    case searching
    /// The regia answers but takes no video yet: nothing to check on the phone.
    case waiting
    case connected
    /// How much of the video the regia has, 0...1.
    case sending(Double)

    /// It searches while the phone goes on asking by itself; it is off when
    /// only the operator can connect it again.
    init(_ connection: ConnectionStatus, sending: RegiaSending? = nil) {
        switch connection {
        case .connected: self = sending.map { .sending($0.progress) } ?? .connected
        case .off, .notPaired, .pairingLost: self = .off
        case .noEvening, .notInEvening, .regiaProblem: self = .waiting
        case .checking, .unreachable, .identityChanged: self = .searching
        }
    }

    /// Of the ring, in its colour.
    fileprivate var share: Double {
        switch self {
        case .off, .searching: 0
        case .waiting, .connected: 1
        case .sending(let progress): min(max(progress, 0), 1)
        }
    }

    /// The ring under it.
    fileprivate static let track = Color(hex: 0x3A3B45)

    /// Of the ring: also with nothing to draw, for the change from one to the other.
    fileprivate var ink: Color {
        switch self {
        case .off: Self.track
        case .searching, .waiting: Palette.yellow
        case .connected, .sending: Palette.green
        }
    }
}

/// The button of the connections: the monitor of the regia in a ring. Grey =
/// off, a yellow arc that turns = searching, whole and yellow = waiting, green =
/// connected, a green arc = how much of the video is sent.
struct RegiaIcon: View {
    let link: RegiaLink

    var body: some View {
        IconStack {
            IconLine(path: Self.ring, width: Self.width, ink: RegiaLink.track)
            if link == .searching {
                LoopingLine(line: IconLine(path: Self.quarter, width: Self.width, ink: Palette.yellow), motion: .turn)
            }
            RingArc(share: link.share, width: Self.width)
                .fill(link.ink)
                .iconAnimation(.easeOut(duration: 0.6), value: link)
            IconLine(path: Self.monitor)
        }
    }

    private static let width = 2.6
    private static let ring = Path.circle(12, 12, radius: RingArc.radius)
    private static let quarter = RingArc.line(share: 0.28)
    private static let monitor = Path.box(6.8, 8, 10.4, 6.6, corner: 1.2) + Path(svg: "M12 14.6v2.2M9.8 16.9h4.4")
}

/// A part of the ring, from the top.
private struct RingArc: Shape {
    static let radius = 10.5

    var share: Double
    let width: Double

    var animatableData: Double {
        get { share }
        set { share = newValue }
    }

    static func line(share: Double) -> Path {
        Path {
            $0.addRelativeArc(center: CGPoint(x: 12, y: 12), radius: radius, startAngle: .degrees(-90), delta: .degrees(360 * share))
        }
    }

    func path(in rect: CGRect) -> Path {
        guard share > 0 else { return Path() }
        return Self.line(share: share).strokedPath(StrokeStyle(lineWidth: width, lineCap: .round))
            .applying(IconGrid.icon.transform(in: rect))
    }
}
