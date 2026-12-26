import CoreGraphics
import Foundation
import Testing

@testable import CutmanCamera

private func pixels(_ image: CGImage?) throws -> [UInt8] { [UInt8](try #require(image?.dataProvider?.data as Data?)) }

/// At a point of the drawing, in its own units (120 x 80).
private func color(_ pixels: [UInt8], _ x: Double, _ y: Double) -> SIMD3<Float> {
    let scale = Double(LUTDrawing.width) / 120
    let at = (Int(y * scale) * LUTDrawing.width + Int(x * scale)) * 4
    return SIMD3(Float(pixels[at]), Float(pixels[at + 1]), Float(pixels[at + 2])) / 255
}

struct LUTDrawingTests {
    private let drawing = LUTDrawing.pixels()

    /// What a LUT must be judged on, where it is drawn.
    private static let places: [(name: String, x: Double, y: Double, color: SIMD3<Float>)] = [
        ("light skin", 8, 60, [0.776, 0.545, 0.4]), ("dark skin", 112, 60, [0.478, 0.294, 0.204]),
        ("red", 34, 48, [0.824, 0.227, 0.188]), ("blue", 86, 48, [0.184, 0.384, 0.769]),
        ("white", 22, 46, [0.925, 0.918, 0.894]), ("a lamp", 60, 4, [1, 0.965, 0.863]),
        ("the dark", 21, 12, [0.106, 0.118, 0.169]), ("the floor", 60, 75, [0.741, 0.714, 0.643]),
    ]

    @Test func itHoldsWhatALUTChanges() {
        for place in Self.places {
            #expect(abs(color(drawing, place.x, place.y) - place.color).max() < 0.01, "\(place.name)")
        }
    }

    /// 44 and 62 points high, on the widest phone at 3x.
    @Test func itIsSharpEnough() {
        #expect(LUTDrawing.height >= 62 * 3 && LUTDrawing.width >= 128 * 3)
        #expect(LUTDrawing.width * 80 == LUTDrawing.height * 120)
    }

    @Test func noneIsTheDrawing() throws {
        #expect(try pixels(LUTDrawing.image(drawing, through: nil)) == drawing)
    }

    /// Every pixel goes through the real table, whatever its size.
    @Test(arguments: [2, 17, 33, 65]) func itIsTheRealTable(size: Int) throws {
        let table = CubeLUT(size: size) { SIMD3(1 - $0.x, $0.y * $0.y, ($0.x + $0.z) / 2) }
        let made = try pixels(LUTDrawing.image(drawing, through: table))
        var worst: Float = 0
        for at in stride(from: 0, to: made.count, by: 4 * 101) {
            func rgb(_ bytes: [UInt8]) -> SIMD3<Float> { SIMD3(Float(bytes[at]), Float(bytes[at + 1]), Float(bytes[at + 2])) / 255 }
            worst = max(worst, abs(rgb(made) - table.color(for: rgb(drawing))).max())
        }
        #expect(worst <= 0.51 / 255)
    }

    /// Two LUTs side by side are told apart: twelve levels of 255 at least, on
    /// at least two of the places.
    @Test func noTwoLookTheSame() throws {
        var recipe = LUTRecipe()
        recipe.contrast = 60
        recipe.temperature = -60
        let tables = [nil] + BuiltInLUT.allCases.map(\.table) + [recipe.table()]
        let tiles = try tables.map { try pixels(LUTDrawing.image(drawing, through: $0)) }
        for (index, one) in tiles.enumerated() {
            for (other, another) in tiles.enumerated() where other > index {
                let apart = Self.places.filter { abs(color(one, $0.x, $0.y) - color(another, $0.x, $0.y)).max() > 12.0 / 255 }
                #expect(apart.count >= 2, "\(index) and \(other): \(apart.map(\.name))")
            }
        }
        // One made here with a light hand changes the tile as little as the
        // video: ten levels at most, but it does.
        recipe.contrast = 30
        recipe.temperature = -25
        #expect(try pixels(LUTDrawing.image(drawing, through: recipe.table())) != drawing)
    }
}

@MainActor
struct LUTPicturesTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("tiles-\(UUID().uuidString)")
    private let driver = FakeDriver(.twoLenses)
    private let table = CubeLUT { SIMD3(1 - $0.x, $0.y, $0.z) }

    private func camera(_ library: LUTLibrary) throws -> CameraController {
        CameraController(
            driver: driver, store: try RecordingStore(root: root.appendingPathComponent("takes")),
            environment: Outside().environment(library: library))
    }

    private func library() throws -> LUTLibrary { try LUTLibrary(root: root.appendingPathComponent("LUT")) }

    private func makeAll(_ camera: CameraController) async {
        await withTaskGroup(of: Void.self) { group in
            for id in [nil] + camera.luts.map(\.id) { group.addTask { await camera.makePicture(of: id) } }
        }
    }

    /// The strip and the page together, again and again, with the camera on,
    /// recording and off: one each, and never a frame of the camera.
    @Test func onePerLUTWhateverTheCameraDoes() async throws {
        let library = try library()
        try library.add(table, named: "Arena", origin: .imported)
        let camera = try camera(library)
        async let strip: Void = makeAll(camera)
        async let page: Void = makeAll(camera)
        _ = await (strip, page)
        #expect(camera.pictures.made == 6, "«Nessuno», four of the app, one imported; the camera is still off")
        let first = camera.pictures.image(for: BuiltInLUT.warm.rawValue)
        await camera.open(camera: true, microphone: true)
        await camera.change {
            $0.lutID = BuiltInLUT.warm.rawValue
            $0.lutIntensity = 0.3
        }
        await makeAll(camera)
        await camera.record(rotation: 90)
        await makeAll(camera)
        await camera.stop()
        await camera.close()
        await makeAll(camera)
        #expect(camera.pictures.made == 6)
        #expect(camera.pictures.image(for: BuiltInLUT.warm.rawValue) === first, "the same picture, not one like it")
    }

    /// Made here, imported, copied, renamed, deleted.
    @Test func itFollowsTheLibrary() async throws {
        let library = try library()
        let camera = try camera(library)
        await makeAll(camera)
        let item = try await camera.saveLUT(table, named: "Il mio 1", origin: .created, use: false)
        #expect(camera.pictures.image(for: item.id) == nil)
        await makeAll(camera)
        #expect(camera.pictures.made == 6, "only the new one")
        let drawing = LUTDrawing.pixels()
        let mine = try pixels(camera.pictures.image(for: item.id))
        #expect(try mine == pixels(LUTDrawing.image(drawing, through: table)))
        #expect(try mine != pixels(camera.pictures.image(for: nil)))
        // «Crea» from this one: another LUT, with its own tile.
        var recipe = LUTRecipe()
        recipe.contrast = 60
        let changed = try await camera.save(recipe, from: item.id, named: "Il mio 2")
        await makeAll(camera)
        #expect(try pixels(camera.pictures.image(for: changed.id)) != mine)
        try await camera.renameLUT(item.id, to: "Arena")
        await makeAll(camera)
        #expect(camera.pictures.made == 7, "a name is not a colour")
        _ = try await camera.deleteLUT(item.id)
        #expect(camera.pictures.image(for: item.id) == nil)
        await camera.makePicture(of: item.id)
        #expect(camera.pictures.image(for: item.id) == nil)
    }

    /// Never the drawing without the LUT in its place: it would be a lie.
    @Test func aDamagedFileHasNoTile() async throws {
        let library = try library()
        let item = try library.add(table, named: "Arena", origin: .imported)
        let file = library.root.appendingPathComponent("\(item.id).lut")
        let whole = try Data(contentsOf: file)
        // As long as before: only reading it tells.
        try (whole.prefix(32) + Data(repeating: 0xFF, count: whole.count - 32)).write(to: file)
        let camera = try camera(try self.library())
        #expect(camera.luts.last?.isDamaged == false)
        await camera.makePicture(of: item.id)
        #expect(camera.pictures.image(for: item.id) == nil && camera.luts.last?.isDamaged == true)
        try whole.write(to: file)
        await camera.makePicture(of: item.id)
        #expect(camera.pictures.image(for: item.id) != nil, "it is tried again")
    }
}
