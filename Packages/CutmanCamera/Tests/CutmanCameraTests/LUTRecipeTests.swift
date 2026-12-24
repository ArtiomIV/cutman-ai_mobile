import Foundation
import Testing

@testable import CutmanCamera

struct LUTRecipeTests {
    private func recipe(_ edit: (inout LUTRecipe) -> Void) -> LUTRecipe {
        var recipe = LUTRecipe()
        edit(&recipe)
        return recipe
    }

    /// Every slider at both ends, alone, and all the corners together.
    private var extremes: [LUTRecipe] {
        let alone = LUTRecipe.Slider.allCases.flatMap { slider in [-100, 100].map { v in recipe { $0[slider] = v } } }
        let corners = (0..<64).map { bits in
            recipe { for (i, slider) in LUTRecipe.Slider.allCases.enumerated() { $0[slider] = bits >> i & 1 == 0 ? -100 : 100 } }
        }
        return alone + corners
    }

    /// The same bits, not nearly.
    @Test func zeroIsNothing() {
        #expect(LUTRecipe().table() == CubeLUT { $0 })
        #expect(LUTRecipe().table().size == 33)
        for base in [BuiltInLUT.warm.table, CubeLUT(size: 65) { $0 * $0 }] { #expect(LUTRecipe().table(from: base) == base) }
    }

    @Test func greysNeverGoBackNorClip() {
        for recipe in extremes {
            let table = recipe.table()
            var last: Float = -1
            for step in 0..<33 {
                let grey = table.entries[step * (1 + 33 + 33 * 33)]
                let luma = BuiltInLUT.luma(grey)
                #expect(luma > last, "\(recipe) at \(step)")
                last = luma
                if step > 0, step < 32 { #expect(grey.min() > 0 && grey.max() < 1, "\(recipe) clips at \(step)") }
            }
            #expect(table.entries.first?.max() == 0)
            #expect(table.entries.last.map { $0.min() > 0.9999 } == true)
        }
    }

    @Test func onlyTemperatureAndTintColourAGrey() {
        for recipe in extremes {
            let grey = recipe.table().color(for: SIMD3(repeating: 0.5))
            let spread = grey.max() - grey.min()
            if recipe.temperature == 0, recipe.tint == 0 {
                #expect(spread < 1e-5, "\(recipe)")
            } else if recipe.saturation > -100 {
                #expect(spread > 0.02, "\(recipe)")
            }
        }
    }

    @Test func eachSliderDoesWhatItSays() {
        func color(_ edit: (inout LUTRecipe) -> Void, _ input: SIMD3<Float>) -> SIMD3<Float> {
            recipe(edit).table().color(for: input)
        }
        let grey = SIMD3<Float>(repeating: 0.5)
        let warm = color({ $0.temperature = 60 }, grey)
        #expect(warm.x > 0.5 && warm.z < 0.5)
        let green = color({ $0.tint = -60 }, grey)
        #expect(green.y > 0.5 && green.x < 0.5)
        #expect(color({ $0.shadows = 60 }, grey / 2).y > 0.27 && color({ $0.shadows = -60 }, grey / 2).y < 0.23)
        #expect(color({ $0.lights = 60 }, grey * 1.5).y > 0.77 && color({ $0.lights = -60 }, grey * 1.5).y < 0.73)
        #expect(color({ $0.contrast = 60 }, grey / 2).y < 0.23 && color({ $0.contrast = 60 }, grey * 1.5).y > 0.77)
        #expect(color({ $0.contrast = -60 }, grey / 2).y > 0.27)
        let skin = SIMD3<Float>(0.8, 0.6, 0.5)
        let dull = color({ $0.saturation = -100 }, skin)
        #expect(dull.max() - dull.min() < 1e-4)
        let vivid = color({ $0.saturation = 60 }, skin)
        #expect(vivid.max() - vivid.min() > 0.32)
        #expect(abs(BuiltInLUT.luma(vivid) - BuiltInLUT.luma(skin)) < 0.005, "the same light")
    }

    /// A red glove stays the red it was: no channel is cut.
    @Test func moreColourNeverChangesTheHue() {
        let glove = SIMD3<Float>(0.9375, 0.125, 0.25)
        let more = recipe { $0.saturation = 100 }.table().color(for: glove)
        let ratio = (glove.z - glove.y) / (glove.x - glove.y)
        #expect(more.max() <= 1 && more.min() >= 0)
        #expect(abs((more.z - more.y) / (more.x - more.y) - ratio) < 0.01)
    }

    @Test func startsFromAnotherLUT() {
        let base = BuiltInLUT.cold.table
        let made = recipe { $0.contrast = 40 }
        let point = SIMD3<Float>(0.25, 0.5, 0.75)
        let wanted = made.table().color(for: base.color(for: point))
        #expect(abs(made.table(from: base).color(for: point) - wanted).max() < 0.002)
    }

    @Test func outsideTheRange() throws {
        var made = LUTRecipe()
        made[.tint] = 900
        #expect(made.tint == 100 && !made.isZero)
        let read = try JSONDecoder().decode(LUTRecipe.self, from: Data(#"{"contrast":-500,"later":1}"#.utf8))
        #expect(read.contrast == -100 && read.tint == 0)
    }
}

@MainActor
struct RecipeControllerTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctl-\(UUID().uuidString)")
    private let driver = FakeDriver(.twoLenses)
    private let outside = Outside()

    private func opened() async throws -> CameraController {
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root.appendingPathComponent("rec")),
            environment: outside.environment(library: try LUTLibrary(root: root.appendingPathComponent("luts"))))
        await camera.open(camera: true, microphone: true)
        return camera
    }

    private func recipe(_ contrast: Int) -> LUTRecipe {
        var recipe = LUTRecipe()
        recipe.contrast = contrast
        return recipe
    }

    @Test(.timeLimit(.minutes(1))) func theLastValueWins() async throws {
        let camera = try await opened()
        for contrast in 1...100 { camera.preview(recipe(contrast), from: nil) }
        await camera.cooking?.value
        let shown = driver.previews.map(\.split).filter { $0 != .off }
        #expect(shown.last == .candidate(recipe(100).table(), intensity: 1))
        #expect(shown.count < 10, "the ones in between are not made")
        // Let go of while one is being made: it does not come back.
        // Made in an instant, it may be over before this test looks: again.
        repeat {
            camera.preview(recipe(5), from: nil)
            while camera.wantedRecipe != nil { await Task.yield() }
        } while camera.cooking == nil
        camera.preview(nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(camera.comparison == nil && driver.previews.last?.split == .off)
    }

    /// Three requests before anything could start.
    @Test func putAwayAndAskedAgainAtOnce() async throws {
        let camera = try await opened()
        camera.preview(recipe(10), from: nil)
        camera.preview(nil)
        camera.preview(recipe(20), from: nil)
        await camera.cooking?.value
        #expect(driver.previews.last?.split == .candidate(recipe(20).table(), intensity: 1))
        #expect(camera.comparison?.kind == .candidate && camera.cooking == nil)
    }

    @Test func savedAndInUse() async throws {
        let camera = try await opened()
        let base = BuiltInLUT.cold.rawValue
        camera.preview(recipe(18), from: base)
        await camera.cooking?.value
        await #expect(throws: LUTError.nameTaken) { try await camera.save(recipe(18), from: base, named: "Freddo") }
        #expect(camera.comparison?.kind == .candidate, "still there to change the name")
        let name = camera.proposedNameForCreatedLUT
        let item = try await camera.save(recipe(18), from: base, named: name)
        #expect(item.name == "Il mio 1" && item.origin == .created)
        #expect(camera.comparison == nil && camera.book.current.lutID == item.id)
        #expect(camera.environment.table(item.id) == recipe(18).table(from: BuiltInLUT.cold.table))
    }
}
