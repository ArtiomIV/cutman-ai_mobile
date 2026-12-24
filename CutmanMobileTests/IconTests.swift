import SwiftUI
import Testing
import UIKit

@testable import CutmanMobile

/// Our own icons (T16.30). With `CUTMAN_ICON_PNGS` set to a folder the
/// pictures are saved there, to be compared with the approved drawings.
@MainActor
@Suite("Icons", .serialized)
struct IconTests {
    // MARK: - Every icon in every state

    struct Sample {
        let name: String
        let icon: AnyView

        init(_ name: String, _ icon: some View) {
            self.name = name
            self.icon = AnyView(icon)
        }
    }

    static let stateful: [Sample] = [
        Sample("regia-connected", RegiaIcon(state: .connected)),
        Sample("regia-searching", RegiaIcon(state: .searching)),
        Sample("regia-off", RegiaIcon(state: .off)),
        Sample("lut", LUTIcon(colors: .of(lutID: "builtin.contrast"))),
        Sample("lut-none", LUTIcon(colors: .of(lutID: nil))),
        Sample("lut-warm", LUTIcon(colors: .of(lutID: "builtin.warm"))),
        Sample("lut-cold", LUTIcon(colors: .of(lutID: "builtin.cold"))),
        Sample("lut-bw", LUTIcon(colors: .of(lutID: "builtin.bw"))),
        Sample("lut-own", LUTIcon(colors: .of(lutID: "made-here"))),
        Sample("pro", ProIcon(iso: 0.9, shutter: 0.2, kelvin: 0.6)),
        Sample("pro-auto", ProIcon()),
        Sample("preset", PresetIcon(selection: "Interno")),
        Sample("aids", AidsIcon(isOn: false)),
        Sample("aids-on", AidsIcon(isOn: true)),
        Sample("clear", ClearViewIcon(isClear: false)),
        Sample("clear-on", ClearViewIcon(isClear: true)),
        Sample("stabilization", StabilizationIcon(isOn: true)),
        Sample("stabilization-off", StabilizationIcon(isOn: false)),
        Sample("lock", LockIcon(isLocked: true)),
        Sample("lock-open", LockIcon(isLocked: false)),
        Sample("iso", ISOIcon(position: nil)),
        Sample("shutter", ShutterIcon(position: 0)),
        Sample("shutter-short", ShutterIcon(position: 1)),
        Sample("focus", FocusIcon(isInFocus: true)),
        Sample("focus-searching", FocusIcon(isInFocus: false)),
        Sample("kelvin", KelvinIcon(color: .light(kelvin: 3200))),
        Sample("kelvin-auto", KelvinIcon(color: .light(kelvin: nil))),
        Sample("kelvin-cold", KelvinIcon(color: .light(kelvin: 6500))),
        Sample("send", SendIcon(isSending: true)),
        Sample("send-idle", SendIcon(isSending: false)),
        Sample("settings", SettingsIcon(isOpen: false)),
    ]
    static let plain = PlainIcon.Name.allCases.map { Sample("plain-\($0)", PlainIcon($0)) }

    @Test("every icon draws inside its square, still, and no two states look the same")
    func drawsEveryState() throws {
        var seen: [Data: String] = [:]
        for sample in Self.stateful + Self.plain {
            let image = try Self.still(sample.icon.frame(width: 240, height: 240))
            #expect(image.size == CGSize(width: 240, height: 240))
            let pixels = try Self.pixels(image)
            #expect(pixels.contains { $0.alpha > 200 }, "\(sample.name) is empty")
            #expect(Self.edge(of: pixels, side: 240).allSatisfy { $0.alpha == 0 }, "\(sample.name) is cut")
            let png = try #require(image.pngData())
            #expect(seen[png] == nil, "\(sample.name) looks like \(seen[png] ?? "")")
            seen[png] = sample.name
            try Self.save(png, "icons/\(sample.name)")
        }
        // A tooth forward is the same gear.
        let closed = try Self.pixels(Self.still(SettingsIcon(isOpen: false).frame(width: 240, height: 240)))
        let open = try Self.pixels(Self.still(SettingsIcon(isOpen: true).frame(width: 240, height: 240)))
        let different = zip(closed, open).filter { abs(Int($0.alpha) - Int($1.alpha)) > 60 }.count
        #expect(different < closed.count / 200)
    }

    @Test("the rope tells its state without motion: green, yellow, neither")
    func ropeColours() throws {
        for size in [CGSize(width: 240, height: 240), CGSize(width: 960, height: 276)] {
            func rope(_ state: RegiaRope) throws -> [Pixel] {
                let view = size.width == 240 ? AnyView(RegiaIcon(state: state)) : AnyView(RegiaDrawing(state: state))
                let image = try Self.still(view.frame(width: size.width, height: size.height))
                if size.width != 240 { try Self.save(#require(image.pngData()), "icons/drawing-\(state)") }
                return try Self.pixels(image)
            }
            let connected = try rope(.connected)
            let searching = try rope(.searching)
            let off = try rope(.off)
            #expect(connected.contains(where: \.isGreen) && !connected.contains(where: \.isYellow))
            #expect(searching.contains(where: \.isYellow) && !searching.contains(where: \.isGreen))
            #expect(!off.contains(where: \.isYellow) && !off.contains(where: \.isGreen))
        }
    }

    // MARK: - Motion

    @Test(
        "Core Animation moves only the states that ask for it",
        arguments: [
            ("regia-connected", 0), ("regia-searching", 1), ("regia-off", 0), ("send", 1), ("send-idle", 0),
            ("lut", 0), ("pro", 0), ("aids-on", 0), ("settings", 0),
        ])
    func loops(name: String, count: Int) async throws {
        let sample = try #require(Self.stateful.first { $0.name == name })
        let window = try await Self.onScreen(sample.icon)
        #expect(Self.loops(in: window) == count)
        let quiet = try await Self.onScreen(sample.icon.iconsStill())
        #expect(Self.loops(in: quiet) == 0)
    }

    @Test("a loop runs only on the screen, and can start again")
    func loopLife() async throws {
        let line = IconLine(path: Path(svg: "M7 11h9"), ink: .yellow)
        let view = LoopingLineView(line: line, motion: .rise)
        view.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        view.layoutIfNeeded()
        #expect(view.layer.animation(forKey: LoopingLineView.animationKey) == nil)
        let window = try await Self.onScreen(Color.black)
        window.addSubview(view)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        #expect(view.layer.animation(forKey: LoopingLineView.animationKey) != nil)
        // What the return from the background calls; the notification itself
        // would reach the whole app the tests run in.
        view.layer.removeAllAnimations()
        view.startAgain()
        #expect(view.layer.animation(forKey: LoopingLineView.animationKey) != nil)
    }

    @Test("the loops really move on the screen")
    func filmStrip() async throws {
        let icons = HStack(spacing: 20) {
            RegiaIcon(state: .searching).frame(width: 90)
            SendIcon(isSending: true).frame(width: 90)
        }
        let window = try await Self.onScreen(VStack(spacing: 30) { icons; RegiaDrawing(state: .searching) }.frame(width: 340, height: 360))
        var frames: Set<Data> = []
        for number in 0..<6 {
            let png = try Self.photo(of: window)
            frames.insert(png)
            try Self.save(png, "film/\(number)")
            try await Task.sleep(for: .milliseconds(130))
        }
        #expect(frames.count > 1)
    }

    @Test("a tap on a moving icon reaches its button")
    func loopsLetTapsThrough() async throws {
        let window = try await Self.onScreen(RegiaIcon(state: .searching).frame(width: 200, height: 200))
        let loop = try #require(Self.loopingView(in: window))
        let middle = loop.convert(CGPoint(x: loop.bounds.midX, y: loop.bounds.midY), to: window)
        #expect(window.hitTest(middle, with: nil)?.isDescendant(of: loop) == false)
    }

    @Observable
    final class Regia {
        var rope: RegiaRope
        var isStill = false
        var width: CGFloat = 200

        init(_ rope: RegiaRope) { self.rope = rope }
    }

    struct Ropes: View {
        let regia: Regia

        var body: some View {
            VStack {
                RegiaIcon(state: regia.rope).frame(width: 100, height: 100)
                RegiaDrawing(state: regia.rope).frame(width: regia.width)
            }
            .iconsStill(regia.isStill)
        }
    }

    @Test("the signal runs three times when the regia connects, then nothing is left")
    func signalRunsThreeTimes() async throws {
        let regia = Regia(.connected)
        let window = try await Self.onScreen(Ropes(regia: regia))
        #expect(Self.loops(in: window) == 0, "already connected at first sight")
        let rest = try Self.photo(of: window)
        for turn in 0..<2 {
            regia.rope = .searching
            try await Self.until("searching") { Self.animations(in: window).filter { $0.repeatCount == .infinity }.count == 2 }
            regia.rope = .connected
            try await Self.until("running") { Self.animations(in: window).filter { $0.repeatCount == 3 }.count == 2 }
            let started = ContinuousClock.now
            var frames: Set<Data> = []
            while Self.loops(in: window) > 0, ContinuousClock.now - started < .seconds(15) {
                let png = try Self.photo(of: window)
                if frames.insert(png).inserted, turn == 0 { try Self.save(png, "signal/\(frames.count)") }
                try await Task.sleep(for: .milliseconds(150))
            }
            #expect(ContinuousClock.now - started > .seconds(4))
            #expect(Self.loops(in: window) == 0)
            #expect(frames.count > 2)
            #expect(try Self.photo(of: window) == rest)
        }
        // Not a new connection: another size, icons stopped and moving again.
        regia.width = 260
        try await Task.sleep(for: .milliseconds(200))
        #expect(Self.loops(in: window) == 0)
        regia.isStill = true
        try await Task.sleep(for: .milliseconds(200))
        regia.isStill = false
        try await Task.sleep(for: .milliseconds(200))
        #expect(Self.loops(in: window) == 0)
    }

    @Test("a return to the foreground restarts a loop, never a run", arguments: [false, true])
    func foreground(isRun: Bool) async throws {
        let view = LoopingLineView(
            line: IconLine(path: Path(svg: "M7 11h9"), ink: .green), motion: isRun ? .run(distance: 8, passes: 3) : .rise)
        view.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        let window = try await Self.onScreen(Color.black)
        window.addSubview(view)
        view.layoutIfNeeded()
        #expect(Self.loops(in: view) == 1)
        view.layer.removeAllAnimations()
        view.startAgain()
        #expect(Self.loops(in: view) == (isRun ? 0 : 1))
    }

    @Observable
    final class Change {
        var isDone = false
    }

    struct Changing: View {
        let change: Change

        var body: some View {
            let isDone = change.isDone
            Grid {
                GridRow {
                    LUTIcon(colors: .of(lutID: isDone ? "builtin.cold" : "builtin.warm"))
                    PresetIcon(selection: isDone)
                    ProIcon(iso: isDone ? 1 : 0, shutter: 0.5, kelvin: 0.5)
                }
                GridRow {
                    StabilizationIcon(isOn: isDone)
                    ISOIcon(position: isDone ? 1 : 0)
                    SettingsIcon(isOpen: isDone)
                }
            }
            .frame(width: 330, height: 220)
        }
    }

    @Test("a change moves the icon once, then it stops; still, it is there at once", arguments: [false, true])
    func oneShots(still: Bool) async throws {
        let change = Change()
        let window = try await Self.onScreen(Changing(change: change).iconsStill(still))
        let before = try Self.photo(of: window)
        change.isDone = true
        // As many pictures as the Mac manages in the second the change lasts.
        var frames: Set<Data> = []
        let end = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(16))
            let png = try Self.photo(of: window)
            if frames.insert(png).inserted, !still { try Self.save(png, "change/\(frames.count)") }
        }
        try await Task.sleep(for: .seconds(1.5))
        let after = try Self.photo(of: window)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try Self.photo(of: window) == after)
        #expect(before != after)
        if still {
            #expect(frames.subtracting([before]) == [after])
        } else {
            #expect(!frames.subtracting([before, after]).isEmpty)
        }
    }

    // MARK: - Values

    @Test("a light has the colour of its band")
    func lights() {
        #expect(Color.light(kelvin: nil) == Palette.muted)
        #expect(Color.light(kelvin: 3200) == Color.light(kelvin: 2500))
        #expect(Color.light(kelvin: 5600) == .white)
        #expect(Color.light(kelvin: 6000) != .white)
    }

    @Test("a slider out of its range stays on the rail")
    func slidersAreClamped() throws {
        func png(_ icon: ProIcon) throws -> Data { try #require(try Self.still(icon.frame(width: 96, height: 96)).pngData()) }
        #expect(try png(ProIcon(iso: 640, shutter: -3, kelvin: 1)) == png(ProIcon(iso: 1, shutter: 0, kelvin: 1)))
        #expect(try png(ProIcon(iso: 0, shutter: 0, kelvin: 0)) != png(ProIcon(iso: 1, shutter: 0, kelvin: 0)))
    }

    @Test("SVG: arcs, mirrored curves, repeated commands, numbers that touch")
    func svg() {
        func box(_ data: String) -> CGRect { Path(svg: data).boundingRect }
        func near(_ one: CGRect, _ other: CGRect) -> Bool {
            abs(one.minX - other.minX) < 0.02 && abs(one.minY - other.minY) < 0.02 && abs(one.maxX - other.maxX) < 0.02
                && abs(one.maxY - other.maxY) < 0.02
        }
        // Over the top going right (clockwise on the screen), under it otherwise.
        #expect(near(box("M4 10a4 4 0 0 1 8 0"), CGRect(x: 4, y: 6, width: 8, height: 4)))
        #expect(near(box("M4 10a4 4 0 0 0 8 0"), CGRect(x: 4, y: 10, width: 8, height: 4)))
        #expect(near(box("M4 10a1 1 0 0 1 8 0"), CGRect(x: 4, y: 6, width: 8, height: 4)))
        // Three quarters of a circle.
        #expect(near(box("M10 10A5 5 0 1 1 15 15"), CGRect(x: 10, y: 5, width: 10, height: 10)))
        #expect(near(box("M6 6l1.4-1.4M7.5 11q.6 4.6 2.6 6.4").integral, CGRect(x: 6, y: 4, width: 5, height: 14)))
        #expect(Path(svg: "M1 2 3 4 5 6") == Path(svg: "M1 2L3 4L5 6"))
        #expect(Path(svg: "M0 0C0 4 4 4 4 0S8-4 8 0") == Path(svg: "M0 0C0 4 4 4 4 0C4-4 8-4 8 0"))
    }

    // MARK: - The sheets to look at

    @Test("the sheet of the approved drawing Q9, and all the others")
    func sheets() throws {
        let titles = [
            "regia-connected": "Collegata", "regia-searching": "La cerca", "regia-off": "Spenta", "lut": "LUT", "pro": "PRO",
            "preset": "Preset", "aids": "Aiuti", "clear": "Libero", "stabilization": "Stabilizzazione", "iso": "ISO",
            "shutter": "Tempo", "focus": "Fuoco", "kelvin": "Kelvin", "send": "Invii", "settings": "Impostazioni",
        ]
        let approved = Self.stateful.filter { titles[$0.name] != nil }
        try Self.save(#require(Self.still(IconSheet(samples: approved, titles: titles), scale: 2).pngData()), "Q9")
        try Self.save(#require(Self.still(IconSheet(samples: Self.stateful), scale: 2).pngData()), "states")
        try Self.save(#require(Self.still(IconSheet(samples: Self.plain), scale: 2).pngData()), "plain")
    }

    // MARK: - Tools

    static func still(_ view: some View, scale: CGFloat = 1) throws -> UIImage {
        let renderer = ImageRenderer(content: view.foregroundStyle(Palette.text).iconsStill())
        renderer.scale = scale
        return try #require(renderer.uiImage)
    }

    static func onScreen(_ view: some View) async throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: view.foregroundStyle(Palette.text).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.background))
        window.isHidden = false
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        return window
    }

    static func photo(of window: UIWindow) throws -> Data {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        return try #require(image.pngData())
    }

    static func loops(in view: UIView) -> Int {
        animations(in: view).count
    }

    static func animations(in view: UIView) -> [CAAnimation] {
        [view.layer.animation(forKey: LoopingLineView.animationKey)].compactMap { $0 } + view.subviews.flatMap(animations)
    }

    static func until(_ what: Comment, _ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
        #expect(condition(), what)
    }

    static func loopingView(in view: UIView) -> LoopingLineView? {
        view as? LoopingLineView ?? view.subviews.lazy.compactMap(loopingView).first
    }

    static func save(_ png: Data, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["CUTMAN_ICON_PNGS"] else { return }
        let file = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: file)
    }

    struct Pixel {
        let red: UInt8
        let green: UInt8
        let blue: UInt8
        let alpha: UInt8

        var isYellow: Bool { red > 200 && green > 160 && blue < 120 }
        var isGreen: Bool { green > 160 && red < 130 && blue < 170 }
    }

    static func pixels(_ image: UIImage) throws -> [Pixel] {
        let source = try #require(image.cgImage)
        let (width, height) = (source.width, source.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(
            CGContext(
                data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        return stride(from: 0, to: bytes.count, by: 4).map {
            Pixel(red: bytes[$0], green: bytes[$0 + 1], blue: bytes[$0 + 2], alpha: bytes[$0 + 3])
        }
    }

    static func edge(of pixels: [Pixel], side: Int) -> [Pixel] {
        pixels.indices.filter { [0, side - 1].contains($0 % side) || [0, side - 1].contains($0 / side) }.map { pixels[$0] }
    }
}

/// The cards of Q9: a 40 pt icon on a 64 pt disc, three to a row.
private struct IconSheet: View {
    let samples: [IconTests.Sample]
    var titles: [String: String] = [:]

    var body: some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            ForEach(Array(stride(from: 0, to: samples.count, by: 3)), id: \.self) { start in
                GridRow {
                    ForEach(start..<min(start + 3, samples.count), id: \.self) { index in
                        HStack(spacing: 16) {
                            samples[index].icon
                                .frame(width: 40, height: 40)
                                .frame(width: 64, height: 64)
                                .background(Color(hex: 0x22232B), in: Circle())
                            Text(titles[samples[index].name] ?? samples[index].name).font(.title3.weight(.semibold))
                            Spacer(minLength: 0)
                        }
                        .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
                        .frame(width: 352)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }
        }
        .padding(40)
        .background(Palette.background)
    }
}
