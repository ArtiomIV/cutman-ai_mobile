import SwiftUI

/// «Invii»: the arrow is yellow and rises only while a video is leaving.
struct SendIcon: View {
    let isSending: Bool

    var body: some View {
        IconStack {
            IconLine(path: Path(svg: "M4 14.5V18a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-3.5"))
            if isSending {
                LoopingLine(line: IconLine(path: Self.arrow, width: 2, ink: Palette.yellow), motion: .rise)
            } else {
                IconLine(path: Self.arrow, width: 2)
            }
        }
    }

    private static let arrow = Path(svg: "M12 15V4.5M8 8.2l4-4 4 4")
}

/// A gear: one click forward when the settings open, one back when they
/// close. One tooth, so at rest it is always the same drawing.
struct SettingsIcon: View {
    let isOpen: Bool

    var body: some View {
        IconStack {
            IconLine(path: Self.gear)
                .rotationEffect(.degrees(isOpen ? 45 : 0))
                .iconAnimation(.snappy(duration: 0.35), value: isOpen)
        }
    }

    private static let gear: Path =
        .circle(12, 12, radius: 3.1) + .circle(12, 12, radius: 6.4)
        + Path(
            svg: "M12 3v2.6M12 18.4V21M3 12h2.6M18.4 12H21M5.6 5.6l1.9 1.9M16.5 16.5l1.9 1.9M5.6 18.4l1.9-1.9"
                // not translated: a drawing
                + "M16.5 7.5l1.9-1.9")
}

/// The icons with no state: `PlainIcon(.close)`.
struct PlainIcon: View {
    enum Name: CaseIterable {
        case back, forward, close, plus, check, more, info, edit, restore
        case monitor, qr, wifi, usb, moon, file, gallery, film
        case compare, zebra, audio, antiflicker
        case play, pause, trash
        case buttons, volumeUp, volumeDown

        /// Drawn full, not as lines.
        fileprivate var isFull: Bool { self == .more || self == .play || self == .pause }
    }

    let name: Name

    init(_ name: Name) {
        self.name = name
    }

    var body: some View {
        IconStack {
            if name.isFull {
                IconArea(path: name.path)
            } else {
                IconLine(path: name.path)
            }
        }
    }
}

extension PlainIcon.Name {
    /// The frame of a picture, common to four of them.
    private static let picture = Path.box(3.5, 5, 17, 14, corner: 2.2)
    private static let speaker = Path(svg: "M4 9.5v5h3.5L12 18.5v-13L7.5 9.5z")

    var path: Path {
        switch self {
        case .back: Path(svg: "M14.5 5.5L8 12l6.5 6.5")
        case .forward: Path(svg: "M9.5 5.5L16 12l-6.5 6.5")
        case .close: Path(svg: "M6 6l12 12M18 6L6 18")
        case .plus: Path(svg: "M12 5v14M5 12h14")
        case .check: Path(svg: "M5 12.5l4.5 4.5L19 7.5")
        case .more: .circle(6, 12, radius: 1.7) + .circle(12, 12, radius: 1.7) + .circle(18, 12, radius: 1.7)
        case .info: .circle(12, 12, radius: 8.6) + Path(svg: "M12 11.2v5M12 7.8v.1")
        case .edit: Path(svg: "M5 19l.8-3.8L16 5l3 3L8.8 18.2z")
        case .restore: Path(svg: "M4.5 5v5h5M5 10a7.6 7.6 0 1 1-.6 4")
        case .monitor: .box(3.5, 5, 17, 11, corner: 1.8) + Path(svg: "M12 16v3.5M8.5 19.5h7")
        case .qr:
            .box(4, 4, 6, 6, corner: 1) + .box(14, 4, 6, 6, corner: 1) + .box(4, 14, 6, 6, corner: 1)
                + Path(svg: "M14 14h2.5v2.5M20 14v6h-6")
        case .wifi:
            Path(svg: "M3.5 9.5a12.5 12.5 0 0 1 17 0M6.5 13a8 8 0 0 1 11 0M9.5 16.3a3.6 3.6 0 0 1 5 0M12 19.3v.1")
        case .usb: .box(7, 9, 10, 11.5, corner: 2) + Path(svg: "M9 9V3.5h6V9M11 5.8v.6M13 5.8v.6")
        case .moon: Path(svg: "M19.5 14.2A8 8 0 0 1 9.8 4.5a8 8 0 1 0 9.7 9.7z")
        case .file:
            Path(svg: "M3.5 7.5a2 2 0 0 1 2-2h4l2 2.5h7a2 2 0 0 1 2 2V17a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2z")
                + Path(svg: "M12 11v5M9.8 13.8L12 16l2.2-2.2")
        case .gallery: Self.picture + Path(svg: "M4 16l4.5-4.5 4 4 2.5-2.5 5 5") + .circle(15.5, 9.3, radius: 1.3)
        case .film: Self.picture + Path(svg: "M8 5v14M16 5v14M3.5 9.7H8M3.5 14.3H8M16 9.7h4.5M16 14.3h4.5")
        case .compare: Self.picture + Path(svg: "M12 3v18M15 9.5h2.5M15 12h2.5M15 14.5h2.5")
        case .zebra: Self.picture + Path(svg: "M7 19l7-14M12 19l7-13M4 15l5-10")
        case .audio: Path(svg: "M5 10v4M9 6.5v11M13 9v6M17 4.5v15M21 10.5v3")
        case .antiflicker: Path(svg: "M3 12c1.5-6 3-6 4.5 0s3 6 4.5 0 3-6 4.5 0 3 6 4.5 0")
        case .play: Path(svg: "M8 5.2L19 12L8 18.8Z")
        case .pause: .box(7, 5, 3.4, 14, corner: 1.2) + .box(13.6, 5, 3.4, 14, corner: 1.2)
        case .trash: Path(svg: "M5 7h14M9.5 7V4.6h5V7M6.8 7l.9 12.4h8.6L17.2 7M10.4 10.5v5.4M13.6 10.5v5.4")
        case .buttons: .box(7, 3, 10, 18, corner: 2.4) + Path(svg: "M4.3 7v3.5M4.3 13v3.5M19.7 12v5")
        case .volumeUp: Self.speaker + Path(svg: "M15.5 12h5M18 9.5v5")
        case .volumeDown: Self.speaker + Path(svg: "M15.5 12h5")
        }
    }
}
