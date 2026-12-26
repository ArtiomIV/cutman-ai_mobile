import SwiftUI
import UIKit

/// The large drawing of «Connessioni» (T1): the phone, three cables, the
/// monitor of the regia. One drawing whose parts change with the state. Core
/// Animation moves them, outside the app; still, it says the same.
struct RegiaDrawing: View {
    let link: RegiaLink
    @Environment(\.iconsMove) private var iconsMove

    var body: some View {
        RegiaScene(scene: RegiaDrawingView.Scene(link), moves: iconsMove)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct RegiaScene: UIViewRepresentable {
    let scene: RegiaDrawingView.Scene
    let moves: Bool

    func makeUIView(context: Context) -> RegiaDrawingView { RegiaDrawingView(scene: scene, moves: moves) }

    func updateUIView(_ view: RegiaDrawingView, context: Context) { view.show(scene, moves: moves) }
}

final class RegiaDrawingView: UIView, CAAnimationDelegate {
    enum Scene: CaseIterable {
        case off, searching, waiting, connected, sending

        init(_ link: RegiaLink) {
            switch link {
            case .off: self = .off
            case .searching: self = .searching
            case .waiting: self = .waiting
            case .connected: self = .connected
            case .sending: self = .sending
            }
        }

        var isLinked: Bool { self == .connected || self == .sending }
    }

    /// The sheet of the sketch; every place below is on it.
    static let grid = CGSize(width: 354, height: 196)
    static let burstKey = "regia.burst"

    private(set) var scene: Scene
    private var moves: Bool
    private var drawnSize = CGSize.zero
    private let parts = RegiaParts()

    init(scene: Scene, moves: Bool) {
        self.scene = scene
        self.moves = moves
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = UIColor(Color(hex: 0x0A0B0F))
        layer.cornerRadius = 20
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.addSublayer(parts.sheet)
        CATransaction.quietly { parts.pose(scene) }
        // iOS may drop the animations of an app in the background.
        NotificationCenter.default.addObserver(
            self, selector: #selector(startLoops), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Made in code only")
    }

    func show(_ next: Scene, moves nextMoves: Bool) {
        guard next != scene || nextMoves != moves else { return }
        let before = scene
        let isSeen = window != nil && nextMoves
        (scene, moves) = (next, nextMoves)
        if next != before {
            if before == .sending, isSeen { parts.dropCards() }
            CATransaction.begin()
            CATransaction.setDisableActions(!isSeen)
            CATransaction.setAnimationDuration(0.35)
            parts.pose(next)
            CATransaction.commit()
            // Of the moment of the connection only.
            if isSeen, next.isLinked, !before.isLinked { burst() }
        }
        startLoops()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != drawnSize, !bounds.isEmpty else { return }
        drawnSize = bounds.size
        let scale = min(bounds.width / Self.grid.width, bounds.height / Self.grid.height)
        CATransaction.quietly {
            parts.sheet.position = CGPoint(x: bounds.midX, y: bounds.midY)
            parts.sheet.transform = CATransform3DMakeScale(scale, scale, 1)
            parts.draw(scale: scale * traitCollection.displayScale)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        startLoops()
    }

    @objc private func startLoops() {
        parts.stopLoops()
        guard window != nil, moves else { return }
        parts.startLoops(scene)
    }

    private func burst() {
        let grow = CAKeyframeAnimation.keyframes("transform.scale", [0.3, 1.7], at: [0, 1])
        let fade = CAKeyframeAnimation.keyframes("opacity", [1, 0], at: [0, 1])
        let burst = CAAnimationGroup()
        burst.animations = [grow, fade]
        burst.animations?.forEach { $0.duration = 0.7 }
        burst.duration = 0.7
        burst.timingFunction = CAMediaTimingFunction(name: .easeOut)
        burst.delegate = self
        parts.ring.add(burst, forKey: Self.burstKey)
    }

    /// Nothing to do, but it must be here: Core Animation takes an ended one off
    /// the layer only when it has this to call (seen on iOS 26.3).
    nonisolated func animationDidStop(_ animation: CAAnimation, finished: Bool) {}
}

/// The parts of the drawing, from the back to the front.
@MainActor
private final class RegiaParts {
    typealias Draw = @MainActor (CGContext) -> Void

    let sheet = CALayer()
    /// Of the moment of the connection.
    let ring = CAShapeLayer()

    private var pictures: [(layer: CALayer, draw: Draw)] = []
    private let monitorLight = CALayer()
    private let glow = CALayer()
    private let cables = CAShapeLayer()
    private var lights: [CAShapeLayer] = []
    private var waves: [CAShapeLayer] = []
    private let monitor = CALayer()
    private let cells = CALayer()
    private var bars: [CAShapeLayer] = []
    private let camera = CALayer()
    private let frame = CAShapeLayer()
    private let scan = CALayer()
    private var cards: [CALayer] = []
    private let done = CALayer()
    private let notice = CALayer()
    private let noticeSign = CAShapeLayer()
    private let cross = CALayer()

    private static let cablePaths = [
        Path(svg: "M104 86C138 40 178 40 218 72"), Path(svg: "M104 96C138 60 176 58 218 84"),
        Path(svg: "M104 106C140 86 176 82 218 96"),
    ]
    /// The one in the middle.
    private static let road = cablePaths[1]
    private static let scanRun = 54.0

    init() {
        sheet.bounds = CGRect(origin: .zero, size: RegiaDrawingView.grid)
        makeRoom()
        makeCables()
        makePhone()
        makeMonitor()
        for _ in 0..<3 {
            let card = CALayer()
            picture(card, in: sheet, CGRect(x: -19, y: -13, width: 38, height: 26), Self.drawCard)
            cards.append(card)
        }
        ring.path = Path.circle(0, 0, radius: 52).cgPath
        ring.position = CGPoint(x: 273, y: 82)
        ring.opacity = 0
        stroke(ring, Palette.green, 3, in: sheet)
        let corner = CGPoint(x: 329, y: 43)
        badge(done, at: corner, Palette.green, CAShapeLayer(), Path(svg: "M-6 .5l4.3 4.3 8-9"), Palette.background, 3)
        badge(notice, at: corner, Palette.yellow, noticeSign, Path(svg: "M0-6.2v6.8M0 5.8v.2"), Palette.background, 3)
        badge(
            cross, at: CGPoint(x: 160, y: 78), Palette.border, CAShapeLayer(), Path(svg: "M-5-5l10 10M5-5l-10 10"), Palette.text, 2.6)
    }

    // MARK: - The states

    /// Every part as it is in this state, also with nothing that moves.
    func pose(_ scene: RegiaDrawingView.Scene) {
        let isLinked = scene.isLinked
        let isWaiting = scene == .waiting
        monitorLight.opacity = isLinked ? 0.9 : isWaiting ? 0.6 : scene == .searching ? 0.3 : 0.12
        glow.opacity = isLinked ? 1 : 0
        cables.strokeColor = UIColor(Self.cable(scene)).cgColor
        cables.lineDashPattern = scene == .off ? [2, 9] : nil
        cables.opacity = scene == .searching ? 0.4 : 1
        lights.forEach { $0.opacity = isLinked ? 1 : 0 }
        waves.forEach { $0.opacity = scene == .searching ? 1 : 0 }
        monitor.opacity = scene == .off ? 0.45 : 1
        // Waiting, the monitor is on but quiet: nothing green.
        cells.opacity = isLinked ? 1 : isWaiting ? 0.7 : 0.12
        bars.forEach { $0.strokeColor = UIColor(isWaiting ? Palette.muted : Palette.green).cgColor }
        camera.opacity = isLinked ? 1 : isWaiting ? 0.4 : 0
        frame.opacity = isLinked ? 1 : 0
        scan.opacity = scene == .searching ? 0.3 : 0
        done.transform = isLinked ? CATransform3DIdentity : Self.shut
        notice.transform = isWaiting ? CATransform3DIdentity : Self.shut
        cross.transform = scene == .off ? CATransform3DIdentity : Self.shut
        CATransaction.quietly {
            for (card, share) in zip(cards, [0.2, 0.62, 1]) {
                card.position = Self.point(share)
                card.opacity = scene == .sending && share < 1 ? 1 : 0
            }
        }
    }

    private static func cable(_ scene: RegiaDrawingView.Scene) -> Color {
        switch scene {
        case .off: Palette.strongBorder
        case .searching: Palette.border
        case .waiting: Palette.yellow
        case .connected, .sending: Color(hex: 0x24543A)
        }
    }

    /// Not zero: a layer cannot come back from there.
    private static let shut = CATransform3DMakeScale(0.001, 0.001, 1)

    func startLoops(_ scene: RegiaDrawingView.Scene) {
        switch scene {
        case .off: break
        case .searching:
            for (number, wave) in waves.enumerated() {
                wave.loop(1.5, [.keyframes("opacity", [0.1, 1, 0.1, 0.1], at: [0, 0.25, 0.7, 1])], phase: 1.5 - 0.22 * Double(number))
            }
            scan.loop(
                3, [.keyframes("transform.translation.y", [-Self.scanRun / 2, Self.scanRun / 2, -Self.scanRun / 2], at: [0, 0.5, 1], eased: true)])
        case .waiting:
            // The sign alone: its badge comes and goes with the state.
            noticeSign.loop(3, [.keyframes("opacity", [1, 0.45, 1], at: [0, 0.5, 1], eased: true)])
        case .connected, .sending:
            let seconds = scene == .sending ? 0.9 : 2
            for (light, phase) in zip(lights, [0, 0.18, 0.31]) {
                // A light as long as a seventh of the cable, in from an end and out at the other.
                light.loop(
                    seconds,
                    [.keyframes("strokeStart", [0, 0, 1], at: [0, 0.123, 1]), .keyframes("strokeEnd", [0, 1, 1], at: [0, 0.877, 1])],
                    phase: seconds * phase)
            }
            for (bar, phase) in zip(bars, [0, 0.3, 0.55, 0.75]) {
                bar.loop(1.8, [.keyframes("transform.scale.y", [0.45, 1.1, 0.45], at: [0, 0.5, 1], eased: true)], phase: phase)
            }
            guard scene == .sending else { return }
            for (number, card) in cards.enumerated() {
                let travel = CAKeyframeAnimation(keyPath: #keyPath(CALayer.position))
                travel.path = Self.road.cgPath
                travel.calculationMode = .paced
                travel.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0.05, 0.55, 0.95)
                card.loop(
                    2.4,
                    [
                        travel, .keyframes("opacity", [0, 1, 1, 0], at: [0, 0.14, 0.82, 1]),
                        .keyframes("transform.scale", [0.4, 1, 1, 0.5], at: [0, 0.14, 0.82, 1]),
                    ],
                    delay: 0.8 * Double(number))
            }
        }
    }

    func stopLoops() {
        (lights + waves + bars + cards + [scan, noticeSign]).forEach { $0.removeAnimation(forKey: LoopingLineView.animationKey) }
    }

    /// The last ones fade where they are.
    func dropCards() {
        for card in cards {
            guard let now = card.presentation(), now.opacity > 0 else { continue }
            let place = CAKeyframeAnimation.keyframes("position", [now.position, now.position], at: [0, 1])
            let fade = CAKeyframeAnimation.keyframes("opacity", [now.opacity, 0], at: [0, 1])
            for part in [place, fade] {
                part.duration = 0.25
                card.add(part, forKey: part.keyPath)
            }
        }
    }

    /// A point of the cable in the middle, by its share of the curve.
    private static func point(_ share: Double) -> CGPoint {
        let start = road.trimmedPath(from: 0, to: max(share, 0.001))
        return start.currentPoint ?? .zero
    }

    // MARK: - Making them

    /// The pictures at the size they are seen, on a new one again.
    func draw(scale: CGFloat) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        format.preferredRange = .standard
        for (layer, draw) in pictures {
            let place = layer.bounds
            layer.contentsScale = scale
            layer.contents = UIGraphicsImageRenderer(size: place.size, format: format).image {
                $0.cgContext.translateBy(x: -place.minX, y: -place.minY)
                draw($0.cgContext)
            }.cgImage
        }
        for shape in shapes { shape.contentsScale = scale }
    }

    private var shapes: [CAShapeLayer] = []

    /// A layer with the coordinates of the sheet inside it too.
    private func picture(_ layer: CALayer, in parent: CALayer, _ place: CGRect, _ draw: @escaping Draw) {
        layer.bounds = place
        layer.position = CGPoint(x: place.midX, y: place.midY)
        parent.addSublayer(layer)
        pictures.append((layer, draw))
    }

    private func stroke(_ layer: CAShapeLayer, _ ink: Color, _ width: Double, in parent: CALayer) {
        layer.strokeColor = UIColor(ink).cgColor
        layer.fillColor = nil
        layer.lineWidth = width
        layer.lineCap = .round
        layer.lineJoin = .round
        parent.addSublayer(layer)
        shapes.append(layer)
    }

    private func fill(_ path: Path, _ ink: Color, in parent: CALayer) {
        let layer = CAShapeLayer()
        layer.path = path.cgPath
        layer.fillColor = UIColor(ink).cgColor
        parent.addSublayer(layer)
        shapes.append(layer)
    }

    private func badge(
        _ layer: CALayer, at place: CGPoint, _ ground: Color, _ line: CAShapeLayer, _ sign: Path, _ ink: Color, _ width: Double
    ) {
        layer.position = place
        sheet.addSublayer(layer)
        fill(.circle(0, 0, radius: 13), ground, in: layer)
        line.path = sign.cgPath
        stroke(line, ink, width, in: layer)
    }

    private func makeRoom() {
        // Wider than the sheet: lying down the drawing is narrower than its card.
        fill(Path(CGRect(x: -200, y: 158, width: 754, height: 38)), Color(hex: 0x14151A), in: sheet)
        fill(Path(CGRect(x: -200, y: 157.2, width: 754, height: 1.5)), Palette.border, in: sheet)
        func beam(_ path: Path) -> Draw {
            { $0.gradient(in: path, [.white.withAlphaComponent(0.34), .white.withAlphaComponent(0)], isDiagonal: false) }
        }
        let phoneLight = CALayer()
        phoneLight.opacity = 0.8
        picture(phoneLight, in: sheet, CGRect(x: 14, y: 0, width: 104, height: 160), beam(Path(svg: "M58 0h16l44 160H14z")))
        picture(monitorLight, in: sheet, CGRect(x: 206, y: 0, width: 134, height: 160), beam(Path(svg: "M264 0h18l58 160H206z")))
        picture(glow, in: sheet, CGRect(x: 173, y: 4, width: 200, height: 164)) { context in
            let green = UIColor(Palette.green)
            context.translateBy(x: 273, y: 86)
            context.scaleBy(x: 1, y: 0.82)
            guard let light = CGGradient.of([green.withAlphaComponent(0.5), green.withAlphaComponent(0)]) else { return }
            context.drawRadialGradient(light, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 100, options: [])
        }
        let shadow = Color.black.opacity(0.5)
        fill(Path(ellipseIn: CGRect(x: 22, y: 158, width: 88, height: 12)), shadow, in: sheet)
        fill(Path(ellipseIn: CGRect(x: 207, y: 157, width: 132, height: 14)), shadow, in: sheet)
    }

    private func makeCables() {
        cables.path = Self.cablePaths.reduce(Path(), +).cgPath
        stroke(cables, Palette.border, 3, in: sheet)
        for (path, start) in zip(Self.cablePaths, [0.38, 0.52, 0.66]) {
            let light = CAShapeLayer()
            light.path = path.cgPath
            light.strokeStart = start
            light.strokeEnd = start + 0.14
            stroke(light, Color(hex: 0x7BE8A9), 3, in: sheet)
            lights.append(light)
        }
        for path in [
            Path(svg: "M112 78a26 26 0 0 1 0 36"), Path(svg: "M126 66a44 44 0 0 1 0 60"), Path(svg: "M140 54a62 62 0 0 1 0 84"),
        ] {
            let wave = CAShapeLayer()
            wave.path = path.cgPath
            stroke(wave, Palette.yellow, 3.5, in: sheet)
            waves.append(wave)
        }
    }

    private func makePhone() {
        picture(CALayer(), in: sheet, CGRect(x: 30, y: 24, width: 72, height: 136)) { context in
            let body = Path.box(33, 27, 66, 130, corner: 14)
            context.fill(body, Palette.background)
            context.edge(body)
            context.gradient(in: .box(37, 31, 58, 122, corner: 10), Self.glass)
            context.stroke(Path(svg: "M46 58v-8h8M78 50h8v8M86 112v8h-8M54 120h-8v-8"), Palette.text.opacity(0.55), 2)
            context.cameraSign(at: CGPoint(x: 66, y: 92), scale: 1.35)
            context.fill(.box(55, 35, 22, 6, corner: 3), .black)
            context.stroke(.circle(66, 141, radius: 7.5), .white, 2)
            context.fill(.circle(66, 141, radius: 4.8), Palette.red)
        }
    }

    private func makeMonitor() {
        picture(monitor, in: sheet, CGRect(x: 214, y: 40, width: 118, height: 122)) { context in
            context.fill(Path(svg: "M266 122h14l4 34h-22z"), Palette.border)
            context.fill(.box(244, 153, 58, 6, corner: 3), Color(hex: 0x3A3B45))
            let body = Path.box(217, 43, 112, 80, corner: 9)
            context.fill(body, Palette.background)
            context.edge(body)
            context.fill(.box(223, 49, 100, 66, corner: 4), Color(hex: 0x15161B))
        }
        picture(cells, in: monitor, CGRect(x: 292, y: 49, width: 31, height: 66)) { context in
            for y in [49.0, 72, 95] { context.fill(.box(292, y, 31, 20, corner: 2), Color(hex: 0x23252E)) }
            context.fill(Path(svg: "M304.5 54.5v9l7-4.5z"), Palette.muted)
            context.stroke(Path(svg: "M297 101.5h21M297 108.5h13"), Palette.muted, 2.4)
        }
        for (x, half) in [(299.0, 3.0), (304.5, 6), (310, 4), (315.5, 2)] {
            let bar = CAShapeLayer()
            bar.path = Path(svg: "M0 \(-half)V\(half)").cgPath
            bar.position = CGPoint(x: x, y: 82)
            stroke(bar, Palette.green, 2.4, in: cells)
            bars.append(bar)
        }
        picture(camera, in: monitor, CGRect(x: 223, y: 49, width: 66, height: 66)) { context in
            context.gradient(in: .box(223, 49, 66, 66, corner: 4), Self.glass)
            context.stroke(Path(svg: "M231.5 69v-11.500h11.5M269 57.5h11.5v11.5M280.5 95v11.5h-11.5M243 106.5h-11.5v-11.5"), Palette.text.opacity(0.55), 1.8)
            context.cameraSign(at: CGPoint(x: 256, y: 82), scale: 1.25)
        }
        frame.path = Path.box(224.5, 50.5, 63, 63, corner: 3).cgPath
        stroke(frame, Palette.green, 3, in: monitor)
        scan.backgroundColor = UIColor(Palette.yellow).cgColor
        scan.bounds = CGRect(x: 0, y: 0, width: 100, height: 12)
        scan.position = CGPoint(x: 273, y: 82)
        monitor.addSublayer(scan)
    }

    private static let glass = [UIColor(Color(hex: 0x27304A)), UIColor(Color(hex: 0x12141C))]

    private static func drawCard(_ context: CGContext) {
        context.fill(.box(-17, -11, 34, 22, corner: 4), Palette.background)
        context.gradient(in: .box(-15.5, -9.5, 31, 19, corner: 3), glass)
        context.stroke(.box(-17, -11, 34, 22, corner: 4), Palette.green, 1.8)
        context.fill(Path(svg: "M-3.5-4.5v9l7-4.5z"), .white)
    }
}

extension CATransaction {
    /// At once, whatever is animating around it.
    fileprivate static func quietly(_ change: () -> Void) {
        begin()
        setDisableActions(true)
        change()
        commit()
    }
}

extension CGGradient {
    fileprivate static func of(_ colors: [UIColor]) -> CGGradient? {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map(\.cgColor) as CFArray, locations: nil)
    }
}

extension CGContext {
    fileprivate func fill(_ path: Path, _ ink: Color) {
        addPath(path.cgPath)
        setFillColor(UIColor(ink).cgColor)
        fillPath()
    }

    fileprivate func stroke(_ path: Path, _ ink: Color, _ width: Double) {
        fill(path.strokedPath(StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)), ink)
    }

    fileprivate func gradient(in path: Path, _ colors: [UIColor], isDiagonal: Bool = true) {
        guard let gradient = CGGradient.of(colors) else { return }
        let box = path.boundingRect
        saveGState()
        addPath(path.cgPath)
        clip()
        drawLinearGradient(
            gradient, start: box.origin, end: CGPoint(x: isDiagonal ? box.maxX : box.minX, y: box.maxY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        restoreGState()
    }

    /// Of a body of metal: light from the top left.
    fileprivate func edge(_ body: Path) {
        gradient(
            in: body.strokedPath(StrokeStyle(lineWidth: 3)), [UIColor(Palette.strongBorder), UIColor(Palette.card)])
    }

    fileprivate func cameraSign(at place: CGPoint, scale: Double) {
        let sign = Path.box(-10.5, -6.5, 14.5, 13, corner: 3.4) + Path(svg: "M4-1.8l6-4v11.6l-6-4z")
        stroke(
            sign.applying(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: place.x, ty: place.y)), Palette.text, 2 * scale)
    }
}
