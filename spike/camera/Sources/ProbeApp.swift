import AVFoundation
import CutmanCamera
import SwiftUI
import UIKit

/// T16.18.C. Started from the PC, one measure per launch:
///   xcrun devicectl device process launch --device <id> <bundle> \
///     -job run -lens wide -fps 30 -lut builtin.contrast -seconds 1800
/// Results: Documents/<name>.json (and .mov with `-keep YES`).
@main
struct ProbeApp: App {
    @State private var probe = Probe()

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .bottomLeading) {
                Color.black.ignoresSafeArea()
                Preview(probe: probe).ignoresSafeArea()
                VStack(alignment: .leading) {
                    Text(probe.line).font(.system(.footnote, design: .monospaced))
                    if !probe.running {
                        Button("Prova 60 secondi (4K 30 con LUT)") { Task { await probe.run(.init(seconds: 60)) } }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding().background(.black.opacity(0.6)).foregroundStyle(.white)
            }
            .task { await probe.start() }
        }
    }
}

struct Job: Codable {
    var lens = "wide"
    var resolution = VideoResolution.uhd4K
    var fps = 30
    var lut: String? = BuiltInLUT.contrast.rawValue
    var stabilization = StabilizationMode.standard
    var seconds = 60
    var rotation = 90
    var limit = SegmentedRecorder.maxFileBytes
    var iso: Float?
    var shutter: Double?
    var antiflicker = true
    var keep = false
    /// `-screen NO`: only the file, to see what the screen costs.
    var screen = true

    init(seconds: Int) { self.seconds = seconds }

    init(_ d: UserDefaults) {
        lens = d.string(forKey: "lens") ?? lens
        resolution = d.string(forKey: "res").flatMap(VideoResolution.init) ?? resolution
        fps = d.object(forKey: "fps") == nil ? fps : d.integer(forKey: "fps")
        lut = d.string(forKey: "lut") ?? lut
        if lut == "none" { lut = nil }
        stabilization = d.string(forKey: "stab").flatMap(StabilizationMode.init) ?? stabilization
        seconds = d.object(forKey: "seconds") == nil ? seconds : d.integer(forKey: "seconds")
        rotation = d.object(forKey: "rotation") == nil ? rotation : d.integer(forKey: "rotation")
        limit = d.string(forKey: "limit").flatMap(Int64.init) ?? limit
        iso = d.object(forKey: "iso") == nil ? nil : d.float(forKey: "iso")
        shutter = d.object(forKey: "shutter") == nil ? nil : d.double(forKey: "shutter")
        antiflicker = d.object(forKey: "antiflicker") == nil ? antiflicker : d.bool(forKey: "antiflicker")
        keep = d.bool(forKey: "keep")
        screen = d.object(forKey: "screen") == nil ? screen : d.bool(forKey: "screen")
    }
}

struct Sample: Codable {
    var second: Double
    var stats: CaptureStats
    var heat: HeatLevel
    var battery: Float
    var memoryMB: Double
    var iso: Float?
    var shutter: Double?
    var offset: Float?
}

struct FileResult: Codable {
    var name: String
    var seconds: Double?
    var bytes: Int64?
    var frames: Int?
    var dropped: Int?
    var error: String?
    /// Start and end of the two tracks: do sound and picture stay together?
    var videoRange: [Double]?
    var audioRange: [Double]?
}

struct Report: Codable {
    var job: Job
    var model: String
    var system: String
    var active: ActiveCapture?
    var stabilizationInUse: StabilizationMode?
    var samples: [Sample] = []
    var events: [String] = []
    var files: [FileResult] = []
    var error: String?
}

@MainActor @Observable
final class Probe {
    var line = "…"
    var running = false
    @ObservationIgnored var engine: CaptureEngine?
    @ObservationIgnored var layer: AVSampleBufferDisplayLayer?
    private var heat = HeatLevel.normal
    private var events: [String] = []

    private var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    func start() async {
        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isBatteryMonitoringEnabled = true
        // Movies of earlier measures, killed ones included: gigabytes nobody
        // needs any more (the ones to look at were copied to the Mac).
        for file in (try? FileManager.default.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "mov" { try? FileManager.default.removeItem(at: file) }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            line = "Fotocamera non permessa"
            return
        }
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        do {
            let engine = try CaptureEngine.make()
            self.engine = engine
            engine.show(on: layer?.sampleBufferRenderer)
            Task {
                for await event in engine.events {
                    if case .pressure(let level) = event { heat = level }
                    events.append("\(Date().formatted(.iso8601)) \(event)")
                }
            }
            write(engine.capabilities, "capabilities")
            line = engine.capabilities.lenses.map { lens in
                let rates = engine.capabilities.frameRates(lens: lens.id, resolution: .uhd4K)
                return "\(lens.zoom)x \(lens.id): 4K \(rates.map(String.init).joined(separator: "/"))"
            }.joined(separator: "\n")
        } catch {
            line = "Errore: \(error)"
            return
        }
        if UserDefaults.standard.string(forKey: "job") == "run" { await run(Job(UserDefaults.standard)) }
    }

    func run(_ job: Job) async {
        guard let engine, !running else { return }
        running = true
        defer { running = false }
        events = []
        var report = Report(job: job, model: Self.model, system: UIDevice.current.systemVersion)
        let name = "\(job.lens)-\(job.resolution.rawValue)-\(job.fps)-\(job.lut ?? "none")-\(Int(Date().timeIntervalSince1970))"
        do {
            var settings = CameraSettings()
            settings.resolution = job.resolution
            settings.wantedFPS = job.fps
            settings.stabilization = job.stabilization
            settings.antiflicker = job.antiflicker
            if let iso = job.iso { settings.iso = .fixed(iso) }
            if let shutter = job.shutter { settings.shutter = .fixed(shutter) }
            try engine.setLUT(job.lut.flatMap(BuiltInLUT.init)?.table, intensity: 1, inVideo: true)
            report.active = try await engine.configure(lens: job.lens, settings: settings, fps: job.fps, audio: true)
            if !job.screen { engine.show(on: nil) }
            await engine.start()
            try await Task.sleep(for: .seconds(2))
            report.stabilizationInUse = await engine.activeStabilization()
            _ = await engine.currentStats(reset: true)
            let folder = documents
            let limit = job.limit
            try await engine.startRecording(rotation: job.rotation, limit: limit) { index in
                folder.appendingPathComponent("\(name)-\(index).mov")
            }
            let started = Date()
            // Close to the end every tenth of a second is worth a line: exposure.
            let step = job.seconds <= 60 ? 0.1 : 1.0
            while Date().timeIntervalSince(started) < Double(job.seconds), heat != .shutdown {
                try await Task.sleep(for: .seconds(step))
                let stats = await engine.currentStats()
                let exposure = await engine.exposure()
                let second = Date().timeIntervalSince(started)
                report.samples.append(
                    Sample(
                        second: second, stats: stats, heat: heat, battery: UIDevice.current.batteryLevel,
                        memoryMB: Self.memoryMB(), iso: exposure?.iso, shutter: exposure?.shutter,
                        offset: exposure?.offset))
                line =
                    "\(name)\n\(Int(second))/\(job.seconds) s  persi \(stats.lateFrames)  "
                    + "LUT \(String(format: "%.1f", stats.renderSeconds / Double(max(1, stats.frames)) * 1000)) ms  \(heat.rawValue)"
                // On disk as it goes: a killed app still tells what it saw.
                if report.samples.count % Int(30 / step) == 0 { write(report, name) }
            }
        } catch {
            report.error = "\(error)"
        }
        for outcome in await engine.stopRecording() {
            var file = FileResult(name: outcome.url.lastPathComponent)
            switch outcome.result {
            case .success(let done):
                file.seconds = done.seconds
                file.bytes = done.bytes
                file.frames = done.frames
                file.dropped = done.dropped
                let asset = AVURLAsset(url: outcome.url)
                file.videoRange = await Self.range(asset, .video)
                file.audioRange = await Self.range(asset, .audio)
            case .failure(let error):
                file.error = "\(error)"
            }
            report.files.append(file)
            if !job.keep { try? FileManager.default.removeItem(at: outcome.url) }
        }
        report.events = events
        write(report, name)
        let lost = (report.samples.last?.stats.lateFrames ?? 0) + report.files.compactMap(\.dropped).reduce(0, +)
        line = "FINITO \(name)\npersi \(lost)  \(heat.rawValue)  \(report.error ?? "")"
    }

    private func write(_ value: some Encodable, _ name: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try? encoder.encode(value).write(to: documents.appendingPathComponent("\(name).json"), options: .atomic)
    }

    private static func range(_ asset: AVURLAsset, _ type: AVMediaType) async -> [Double]? {
        guard let track = try? await asset.loadTracks(withMediaType: type).first,
            let range = try? await track.load(.timeRange)
        else { return nil }
        return [range.start.seconds, range.end.seconds]
    }

    private static func memoryMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_000_000 : -1
    }

    private static var model: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

/// The frames of the engine, turned upright (the app is portrait).
struct Preview: UIViewRepresentable {
    let probe: Probe

    final class View: UIView {
        let video = AVSampleBufferDisplayLayer()
        override init(frame: CGRect) {
            super.init(frame: frame)
            video.videoGravity = .resizeAspect
            layer.addSublayer(video)
        }
        required init?(coder: NSCoder) { nil }
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video.bounds = CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width)
            video.position = CGPoint(x: bounds.midX, y: bounds.midY)
            video.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 2))
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> View {
        let view = View()
        probe.layer = view.video
        probe.engine?.show(on: view.video.sampleBufferRenderer)
        return view
    }

    func updateUIView(_ view: View, context: Context) {}
}
