import Foundation
import Testing

@testable import CutmanCamera

private let identity2 = """
    0 0 0
    1 0 0
    0 1 0
    1 1 0
    0 0 1
    1 0 1
    0 1 1
    1 1 1
    """

private func cube(_ text: String) throws -> CubeLUT { try CubeLUT(cube: Data(text.utf8)) }

struct CubeLUTTests {
    @Test func readsAFile() throws {
        let lut = try cube("# made by\r\nTITLE \"x\"\r\nLUT_3D_SIZE 2\r\n" + identity2.replacingOccurrences(of: "\n", with: "\r\n"))
        #expect(lut.size == 2)
        #expect(lut.entries[1] == SIMD3(1, 0, 0))
        let color = SIMD3<Float>(0.2, 0.5, 0.8)
        let same = lut.color(for: color)
        #expect(abs(same - color).max() < 1e-6)
    }

    @Test func respectsTheDomain() throws {
        let lut = try cube("LUT_3D_SIZE 2\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 2 2 2\n" + identity2)
        #expect(lut.color(for: SIMD3(1, 0, 0)).x == 0.5)
    }

    @Test(arguments: [
        ("LUT_1D_SIZE 2\n0 0 0\n1 1 1", CubeError.oneDimensional),
        ("0 0 0", .missingSize), ("", .missingSize),
        ("LUT_3D_SIZE 66", .unsupportedSize(66)), ("LUT_3D_SIZE 1", .unsupportedSize(1)),
        ("LUT_3D_SIZE 99999999999999999999", .badLine(1)),
        ("LUT_3D_SIZE 2\n0 0 0", .wrongCount(expected: 8, found: 1)),
        ("LUT_3D_SIZE 2\n0 0 nan", .badLine(2)), ("LUT_3D_SIZE 2\n0 inf 0", .badLine(2)),
        ("LUT_3D_SIZE 2\n0 0", .badLine(2)), ("LUT_3D_SIZE 2\nhello", .badLine(2)),
        ("LUT_3D_SIZE 2\nDOMAIN_MIN 1 0 0\n" + identity2, .badDomain),
        ("LUT_3D_SIZE 2\n" + identity2 + "\n0 0 0", .wrongCount(expected: 8, found: 9)),
    ])
    func refuses(_ text: String, _ error: CubeError) {
        #expect(throws: error) { try cube(text) }
    }

    @Test func oddFilesOfOtherPrograms() throws {
        let bom = Data([0xEF, 0xBB, 0xBF])
        #expect(try CubeLUT(cube: bom + Data(("LUT_3D_SIZE 2\n" + identity2).utf8)).size == 2)
        // Old Mac line ends, and a title that is not UTF-8.
        var old = Data("TITLE \"".utf8) + Data([0xE8]) + Data("\"\rLUT_3D_SIZE 2\r".utf8)
        old += Data(identity2.replacingOccurrences(of: "\n", with: "\r").utf8)
        #expect(try CubeLUT(cube: old).entries.count == 8)
        #expect(throws: CubeError.notText) { try CubeLUT(cube: Data([0xFF, 0xFE, 0x4C, 0])) }
        #expect(throws: CubeError.missingSize) { try CubeLUT(cube: Data(repeating: 10, count: 1_000_000)) }
    }

    @Test func refusesAHugeFile() {
        #expect(throws: CubeError.tooLarge) { try CubeLUT(cube: Data(count: CubeLUT.maxFileBytes + 1)) }
    }

    @Test func exportedFileReadsBack() throws {
        let lut = CubeLUT(size: 5) { $0 * SIMD3(0.9, 1, 0.7) }
        #expect(try CubeLUT(cube: lut.cubeFile(title: "a\"b\nLUT_1D_SIZE 3")) == lut)
    }

    @Test(arguments: BuiltInLUT.allCases) func builtIns(_ builtIn: BuiltInLUT) {
        let lut = builtIn.table
        #expect(lut.size == 33)
        #expect(lut.color(for: .zero).max() < 0.001)
        #expect(lut.color(for: .one).y > 0.99)
        if builtIn == .blackAndWhite {
            let grey = lut.color(for: SIMD3(0.9, 0.2, 0.1))
            #expect(abs(grey.x - grey.y) < 1e-5 && abs(grey.y - grey.z) < 1e-5)
        }
    }
}

func abs(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(Swift.abs(v.x), Swift.abs(v.y), Swift.abs(v.z)) }
