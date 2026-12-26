import CoreVideo
import Foundation
import Metal
import Testing

@testable import CutmanCamera

/// Times, not checks: `CUTMAN_MEASURE=1 swift test -c release -Xswiftc
/// -enable-testing --filter Measures`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CUTMAN_MEASURE"] != nil))
struct Measures {
    private func median(_ values: [Double]) -> String {
        String(format: "%.2f ms (worst %.2f)", values.sorted()[values.count / 2] * 1000, (values.max() ?? 0) * 1000)
    }

    @Test func previewOnA4KFrame() async throws {
        print("MEASURE GPU:", MTLCreateSystemDefaultDevice()?.name ?? "none")
        let source = try frame(SIMD3(0.7, 0.4, 0.2), width: 3840, height: 2160)
        let setups: [(String, (inout PreviewSetup) -> Void)] = [
            ("nothing", { _ in }), ("compare LUT", { $0.split = .lut }),
            ("candidate", { $0.split = .candidate(BuiltInLUT.warm.table, intensity: 1) }),
            ("frozen", { $0.split = .frozen }), ("frozen, live", { $0.split = .frozen }),
            ("peaking", { $0.peaking = true }), ("zebra", { $0.zebra = true }),
            ("compare + peaking + zebra", { ($0.split, $0.peaking, $0.zebra) = (.lut, true, true) }),
        ]
        for (name, edit) in setups {
            let light = name == "frozen, live" ? LightChange(times: [0.6, 0.5, 0.4]) : nil
            let router = try FrameRouter()
            try router.lut.setLUT(BuiltInLUT.contrast.table)
            var setup = PreviewSetup()
            edit(&setup)
            router.setPreview(setup)
            let screen = Screen()
            var whole: [Double] = []
            var queue: [Double] = []
            var render: [Double] = []
            for i in 0..<60 {
                let started = Date()
                let result = router.route(
                    source, isRecording: false, light: light, write: { _ in }, deliver: { screen.show($0.value) })
                queue.append(Date().timeIntervalSince(started) - result.renderSeconds)
                render.append(result.renderSeconds)
                while result.screen == nil, screen.count <= i { try await Task.sleep(for: .microseconds(50)) }
                whole.append(Date().timeIntervalSince(started) - result.renderSeconds)
            }
            print("MEASURE \(name): LUT \(median(render)); on the frames' queue \(median(queue)); to the picture \(median(whole))")
        }
    }

    @Test func tables() throws {
        var recipe = LUTRecipe()
        for slider in LUTRecipe.Slider.allCases { recipe[slider] = 30 }
        let base = BuiltInLUT.cold.table
        let composer = try PreviewComposer()
        let small = try #require(SmallFrame(frame(SIMD3(0.7, 0.4, 0.2), width: 3840, height: 2160), rotation: 90))
        let source = try frame(SIMD3(0.7, 0.4, 0.2), width: 3840, height: 2160)
        func time(_ name: String, _ work: () throws -> Void) rethrows {
            var all: [Double] = []
            for _ in 0..<20 {
                let started = Date()
                try work()
                all.append(Date().timeIntervalSince(started))
            }
            print("MEASURE \(name): \(median(all))")
        }
        time("recipe from zero") { _ = recipe.table() }
        time("recipe from a LUT") { _ = recipe.table(from: base) }
        var shade: Float = 0
        try time("table to the GPU") {
            shade += 0.01
            let table = CubeLUT { $0 * shade }
            var setup = PreviewSetup()
            setup.split = .candidate(table, intensity: 1)
            try composer.set(setup)
        }
        time("small frame from 4K") { _ = SmallFrame(source, rotation: 90) }
        time("one thumbnail") { _ = small.image(with: base) }
        let big = CubeLUT(size: 65) { $0 }.cubeFile(title: "x")
        try time("read a .cube of 65") { _ = try CubeLUT(cube: big) }
    }
}
