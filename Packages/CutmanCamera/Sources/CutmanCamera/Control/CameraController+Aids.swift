import Foundation

/// «Fuoco», «Zebra», «Audio»: on the screen only, never in the file. Not in the
/// presets: they are of who films, not of the place.
public struct CameraAids: Codable, Sendable, Equatable {
    /// Green on the edges that are sharp.
    public var peaking = false
    /// Stripes on what is too bright, measured BEFORE the LUT: it says when
    /// the sensor loses detail, which no LUT gives back.
    public var zebra = false
    /// The levels of the microphone.
    public var audio = false

    public init() {}
}

extension CameraAids {
    /// See `TolerantDecoding.swift`.
    public init(from decoder: any Decoder) throws {
        self.init()
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        peaking = saved.tolerant(.peaking, false)
        zebra = saved.tolerant(.zebra, false)
        audio = saved.tolerant(.audio, false)
    }
}

extension CameraController {
    static let topAidsFPS = 60

    /// Remembered at once; also while recording.
    public func setAids(_ edit: (inout CameraAids) -> Void) {
        edit(&aids)
        showPreview()
        followAudio()
        remember()
    }

    /// Above 60 fps focus and zebra are not drawn: the phone is already at its
    /// limit. The choice stays and they come back with the rate. The audio
    /// levels work at every rate.
    public var areAidsOffForRate: Bool {
        guard let active else { return false }
        return (aids.peaking || aids.zebra) && active.fps > Self.topAidsFPS
    }

    /// The reason to show, or `nil`.
    public var aidsOffText: String? {
        guard areAidsOffForRate, let active else { return nil }
        return String(localized: "A \(String(active.fps)) fps fuoco e zebra sono spenti. Tornano a 60 fps o meno.")
    }

    /// Reads the meter fifteen times a second into `live.audio`, while the
    /// aid is on and the camera open.
    func followAudio() {
        let wanted = aids.audio && state != .off && !state.isUnavailable
        guard wanted != (hearing != nil) else { return }
        driver.setAudioMeter(wanted)
        hearing?.cancel()
        hearing = nil
        guard wanted else {
            live.audio = []
            return
        }
        hearing = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let now = self.driver.audioLevels()
                if self.live.audio != now { self.live.audio = now }
                try? await Task.sleep(for: .milliseconds(66))
            }
        }
    }
}
