import Foundation
import Testing

@testable import CutmanCamera

/// What the camera saved with the first version (T16.18.E), as its encoder
/// wrote it. Never edit: a later version must go on reading it.
private let golden = """
    {"book":{"activeID":"2FC8F304-9F89-4DE3-B12F-E6E0403F3473",
    "current":{"antiflicker":true,"focus":{"auto":{}},"iso":{"auto":{}},"lutInVideo":true,"lutIntensity":1,
    "resolution":"uhd4K","shutter":{"auto":{}},"stabilization":"standard","wantedFPS":25,"whiteBalance":{"auto":{}}},
    "presets":[
    {"id":"980E45A3-4080-4CE2-8253-272F2CE19C45","name":"Ring","settings":{"antiflicker":false,
    "focus":{"fixed":{"_0":0.5}},"iso":{"fixed":{"_0":400}},"lutID":"warm","lutInVideo":false,"lutIntensity":0.5,
    "resolution":"hd1080","shutter":{"fixed":{"_0":0.01}},"stabilization":"cinematic","wantedFPS":60,
    "whiteBalance":{"fixed":{"_0":{"kelvin":5600,"tint":10}}}}},
    {"id":"2FC8F304-9F89-4DE3-B12F-E6E0403F3473","name":"Angolo","settings":{"antiflicker":true,
    "focus":{"auto":{}},"iso":{"auto":{}},"lutInVideo":true,"lutIntensity":1,"resolution":"uhd4K",
    "shutter":{"auto":{}},"stabilization":"standard","wantedFPS":30,"whiteBalance":{"auto":{}}}}]},
    "galleryCopy":false,"lensID":"wide@2","measured":{"uhd4K-30":210000000}}
    """

struct CameraMemoryTests {
    private func read(_ text: String) -> (memory: CameraMemory?, isWhole: Bool) { CameraMemory.read(Data(text.utf8)) }

    @Test func todaysFileIsReadWhole() throws {
        let (saved, isWhole) = read(golden)
        let memory = try #require(saved)
        #expect(isWhole)
        #expect(memory.lensID == "wide@2" && !memory.galleryCopy && memory.measured == ["uhd4K-30": 210_000_000])
        #expect(memory.book.active?.name == "Angolo" && memory.book.isModified)
        #expect(memory.book.current.wantedFPS == 25)
        var ring = CameraSettings()
        ring.resolution = .hd1080
        ring.wantedFPS = 60
        ring.stabilization = .cinematic
        ring.antiflicker = .off
        ring.iso = .fixed(400)
        ring.shutter = .fixed(0.01)
        ring.focus = .fixed(0.5)
        ring.whiteBalance = .fixed(WhiteBalance(kelvin: 5600, tint: 10))
        ring.lutID = "warm"
        ring.lutIntensity = 0.5
        ring.lutInVideo = false
        #expect(memory.book.presets.first?.settings == ring)
        #expect(memory.book.current.antiflicker == .hz50 && memory.book.presets[1].settings.antiflicker == .hz50)
        // And what is written now is read back the same.
        #expect(CameraMemory.read(try JSONEncoder().encode(memory)).memory == memory)
    }

    /// Every key of the settings, missing or with a value of another version.
    @Test(arguments: [
        "antiflicker", "custom", "focus", "iso", "lutID", "lutInVideo", "lutIntensity", "resolution", "saveFormat",
        "shutter", "stabilization", "wantedFPS", "whiteBalance",
    ])
    func oneSettingNeverLosesTheRest(_ key: String) throws {
        for strange in [nil, ["later": 1]] as [Any?] {
            var raw = try #require(try JSONSerialization.jsonObject(with: Data(golden.utf8)) as? [String: Any])
            var book = try #require(raw["book"] as? [String: Any])
            var presets = try #require(book["presets"] as? [[String: Any]])
            var settings = try #require(presets[0]["settings"] as? [String: Any])
            settings[key] = strange
            presets[0]["settings"] = settings
            book["presets"] = presets
            raw["book"] = book
            let memory = try #require(CameraMemory.read(try JSONSerialization.data(withJSONObject: raw)).memory)
            #expect(memory.book.presets.map(\.name) == ["Ring", "Angolo"])
            let ring = try #require(memory.book.presets.first?.settings)
            #expect(key == "wantedFPS" ? ring.wantedFPS == 30 : ring.wantedFPS == 60)
            #expect(key == "iso" ? ring.iso == .auto : ring.iso == .fixed(400))
            #expect(ring.antiflicker == (key == "antiflicker" ? .hz50 : .off))
        }
    }

    @Test func unknownWordsTakeTheDefault() throws {
        let memory = try #require(
            read(
                golden.replacingOccurrences(of: "\"hd1080\"", with: "\"uhd8K\"")
                    .replacingOccurrences(of: "\"cinematic\"", with: "\"hyper\"")
            ).memory)
        #expect(memory.book.presets[0].settings.resolution == .uhd4K)
        #expect(memory.book.presets[0].settings.stabilization == .standard)
        #expect(memory.book.presets[0].settings.iso == .fixed(400))
    }

    @Test func missingOuterKeysTakeTheDefault() throws {
        let memory = try #require(read(#"{"book":{"presets":[]}}"#).memory)
        #expect(memory == CameraMemory())
    }

    @Test func oneBrokenPresetLeavesTheOthersAndIsSaid() throws {
        let (memory, isWhole) = read(
            golden.replacingOccurrences(of: "980E45A3-4080-4CE2-8253-272F2CE19C45", with: "?"))
        #expect(memory?.book.presets.map(\.name) == ["Angolo"])
        #expect(!isWhole)
    }

    @Test(arguments: ["", "not json", "[]", "{}", #"{"book":7}"#, #"{"book":{}}"#])
    func unreadableIsNotEmpty(_ text: String) {
        #expect(read(text).memory == nil)
    }
}
