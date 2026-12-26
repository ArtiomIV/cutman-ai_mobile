import Foundation
import Testing

@testable import CutmanCamera

struct AntiflickerTests {
    private let sensor = 0.00002...1.0

    /// Against the physics, not against the code: the light a frame takes in
    /// is the same wherever the shutter opens.
    private func bands(_ shutter: Double, mains: Int) -> Double {
        let pulse = 1 / Double(2 * mains)
        let part = (shutter / pulse).truncatingRemainder(dividingBy: 1)
        return min(part, 1 - part)
    }

    @Test(arguments: 24...120) func everySafeShutterAndNoOther(fps: Int) {
        for (lights, mains) in [(Antiflicker.hz50, 50), (.hz60, 60)] {
            let safe = lights.safeShutters(fps: fps)
            #expect(safe == safe.sorted(by: >))
            #expect(safe.allSatisfy { bands($0, mains: mains) < 1e-9 && $0 <= 1 / Double(fps) + 1e-9 })
            #expect(safe.count == 2 * mains / fps, "as many as the pulses in a frame")
            #expect(safe.allSatisfy { lights.isSafe($0, fps: fps) })
            for stop in ShutterScale(range: sensor, fps: fps).stops {
                #expect(lights.isSafe(stop, fps: fps) == (bands(stop, mains: mains) < 1e-6), "1/\(1 / stop)")
            }
            #expect(Set(lights.automaticShutters(fps: fps, in: sensor)).isSubset(of: safe))
        }
        #expect(Antiflicker.off.safeShutters(fps: fps).isEmpty && !Antiflicker.off.isSafe(0.01, fps: fps))
    }

    @Test(arguments: [
        (24, [50, 100], [60, 120]), (25, [50, 100], [60, 120]), (30, [50, 100], [60, 120]), (50, [50, 100], [60, 120]),
        (60, [100], [60, 120]), (100, [100], [120]), (120, [], [120]),
    ] as [(Int, [Int], [Int])]) func whatAutoUses(fps: Int, at50: [Int], at60: [Int]) {
        #expect(Antiflicker.hz50.automaticShutters(fps: fps, in: sensor) == at50.map { 1 / Double($0) })
        #expect(Antiflicker.hz60.automaticShutters(fps: fps, in: sensor) == at60.map { 1 / Double($0) })
    }

    @Test func theOnesOfTheSpec() {
        #expect(Antiflicker.hz60.isSafe(1.0 / 30, fps: 30) && !Antiflicker.hz60.isSafe(1.0 / 30, fps: 50))
        #expect(!Antiflicker.hz50.isSafe(1.0 / 30, fps: 30) && Antiflicker.hz50.isSafe(1.0 / 25, fps: 25))
        #expect(Antiflicker.hz60.isSafe(1.0 / 120, fps: 120) && !Antiflicker.hz60.isSafe(1.0 / 125, fps: 120))
        #expect(!Antiflicker.hz50.isSafe(1.0 / 250, fps: 30))
    }

    @Test func onlyWhatTheSensorCanDo() {
        #expect(Antiflicker.hz50.safeShutters(fps: 25, in: 0.015...0.03) == [0.03, 0.02])
        #expect(Antiflicker.hz50.safeShutters(fps: 25, in: 0.00001...0.005).isEmpty)
        #expect(Antiflicker.hz50.automaticShutters(fps: 25, in: 0.015...1) == [0.02])
        #expect(Antiflicker.hz50.safeShutters(fps: 0).isEmpty)
    }

    // MARK: - Saved

    private struct Saved: Codable, Equatable { var antiflicker: Antiflicker }
    /// How the versions with only a switch read it.
    private struct Old: Codable { var antiflicker: Bool }

    private func read(_ value: String) throws -> Antiflicker {
        try JSONDecoder().decode(Saved.self, from: Data(#"{"antiflicker":\#(value)}"#.utf8)).antiflicker
    }

    @Test func theOldSwitch() throws {
        #expect(try read("true") == .hz50)
        #expect(try read("false") == .off)
        #expect(try read("60") == .hz60 && read("50") == .hz50)
        for strange in ["400", #""on""#, "{}"] { #expect(throws: DecodingError.self) { try read(strange) } }
    }

    @Test(arguments: Antiflicker.allCases) func writtenAndReadBack(lights: Antiflicker) throws {
        let data = try JSONEncoder().encode(Saved(antiflicker: lights))
        #expect(try JSONDecoder().decode(Saved.self, from: data).antiflicker == lights)
        let old = try? JSONDecoder().decode(Old.self, from: data).antiflicker
        #expect((old ?? true) == (lights != .off), "an older app: on or off is right, 60 Hz is its default")
    }
}
