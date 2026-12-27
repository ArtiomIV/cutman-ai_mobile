import CoreVideo

/// How many points of a frame have each value, for red, green and blue: 256
/// bins a channel, in the camera's own codes.
struct ToneHistogram: Sendable, Equatable {
    static let bins = 256
    /// Points looked at: enough for the tones, nothing next to a 4K frame.
    static let columns = 64
    static let rows = 36

    /// Red, then green, then blue; each adds up to the same.
    var counts = [Float](repeating: 0, count: 3 * bins)

    init() {}

    /// Only reads the frame, 8 or 10 bit. `nil` = it cannot be read.
    init?(_ frame: CVPixelBuffer) {
        guard CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(frame, 0),
            let chroma = CVPixelBufferGetBaseAddressOfPlane(frame, 1)
        else { return nil }
        let reading = LUTRenderer.Reading(CameraCurve(frame))
        let isTenBit = CameraCurve.isTenBit(frame)
        let (lumaRow, chromaRow) = (
            CVPixelBufferGetBytesPerRowOfPlane(frame, 0), CVPixelBufferGetBytesPerRowOfPlane(frame, 1)
        )
        let (width, height) = (CVPixelBufferGetWidthOfPlane(frame, 0), CVPixelBufferGetHeightOfPlane(frame, 0))
        let (chromaWidth, chromaHeight) = (
            CVPixelBufferGetWidthOfPlane(frame, 1), CVPixelBufferGetHeightOfPlane(frame, 1)
        )
        // Ten bits lie at the top of sixteen.
        func code(_ base: UnsafeMutableRawPointer, _ row: Int, _ place: Int) -> Float {
            isTenBit
                ? Float(base.load(fromByteOffset: row + place * 2, as: UInt16.self)) / 64
                : Float(base.load(fromByteOffset: row + place, as: UInt8.self))
        }
        let (zero, range, colours) = (reading.codes.y, reading.codes.z, reading.codes.w)
        for y in 0..<Self.rows {
            let line = (2 * y + 1) * height / (2 * Self.rows) * lumaRow
            let chromaLine = (2 * y + 1) * chromaHeight / (2 * Self.rows) * chromaRow
            for x in 0..<Self.columns {
                let light = (code(luma, line, (2 * x + 1) * width / (2 * Self.columns)) - zero) / range
                let place = (2 * x + 1) * chromaWidth / (2 * Self.columns) * 2
                let cb = (code(chroma, chromaLine, place) - zero * 8) / colours
                let cr = (code(chroma, chromaLine, place + 1) - zero * 8) / colours
                add(light + reading.matrix.x * cr, 0)
                add(light - reading.matrix.y * cb - reading.matrix.z * cr, 1)
                add(light + reading.matrix.w * cb, 2)
            }
        }
    }

    private mutating func add(_ value: Float, _ channel: Int) {
        let top = Float(Self.bins - 1)
        counts[channel * Self.bins + Int((value * top).rounded().clamped(to: 0...top))] += 1
    }

    /// The same frame once its tones have gone through the curves.
    func through(_ curves: ToneCurves) -> ToneHistogram {
        var made = ToneHistogram()
        for channel in 0..<3 {
            let first = channel * Self.bins
            for bin in first..<first + Self.bins where counts[bin] > 0 {
                // Between two bins it goes a part to each.
                let place = curves.values[bin] * Float(Self.bins - 1)
                let below = min(Int(place), Self.bins - 2)
                let above = place - Float(below)
                made.counts[first + below] += counts[bin] * (1 - above)
                made.counts[first + below + 1] += counts[bin] * above
            }
        }
        return made
    }
}

/// What the tones of a frame become, channel by channel, 0...1.
struct ToneCurves: Sendable, Equatable {
    /// Half the width a curve is smoothed over: the tones of a frame are few,
    /// and steps would show as edges in a sky.
    static let smoothing = 6
    static let identity = ToneCurves(values: (0..<3 * ToneHistogram.bins).map { Float($0 % 256) / 255 })

    /// As in `ToneHistogram.counts`.
    var values: [Float]

    private init(values: [Float]) { self.values = values }

    /// The curves that give `now` the tones of `before`: the darkest tenth of
    /// one becomes the darkest tenth of the other, and so on up.
    init(from now: ToneHistogram, to before: ToneHistogram) {
        values = (0..<3).flatMap { channel -> [Float] in
            let part = channel * ToneHistogram.bins..<(channel + 1) * ToneHistogram.bins
            return Self.curve(from: Array(now.counts[part]), to: Array(before.counts[part]))
        }
    }

    private static func curve(from now: [Float], to before: [Float]) -> [Float] {
        let top = now.count - 1
        var known: [(bin: Int, value: Float)] = []
        var (at, left) = (0, before[0])
        for (bin, count) in now.enumerated() where count > 0 {
            var (missing, taken, sum) = (count, Float(0), Float(0))
            while missing > 0, at <= top {
                let part = min(missing, left)
                (missing, left, taken, sum) = (missing - part, left - part, taken + part, sum + part * Float(at))
                if left <= 0 {
                    at += 1
                    if at <= top { left = before[at] }
                }
            }
            // The last points, for the rounding of the sums.
            if taken > 0 { known.append((bin, sum / taken)) }
        }
        guard let first = known.first, let last = known.last else { return (0...top).map { Float($0) / Float(top) } }
        if first.bin > 0 { known.insert((0, 0), at: 0) }
        // Brighter than anything seen: in proportion.
        if last.bin < top { known.append((top, min(Float(top), last.value * Float(top) / Float(max(1, last.bin))))) }

        var curve = [Float](repeating: 0, count: now.count)
        for (from, to) in zip(known, known.dropFirst()) {
            for bin in from.bin...to.bin {
                curve[bin] = from.value + (to.value - from.value) * Float(bin - from.bin) / Float(to.bin - from.bin)
            }
        }
        if known.count == 1 { curve = curve.map { _ in first.value } }
        return (0...top).map { bin in
            let near = max(0, bin - smoothing)...min(top, bin + smoothing)
            return near.reduce(0) { $0 + curve[$1] } / Float(near.count) / Float(top)
        }
    }
}

/// Keeps the left half of the PRO comparison as it was before the change.
///
/// Not worked out from ISO and shutter: with one stop less the iPhone lifts the
/// tones by itself, and the left came out at 35 instead of 20 (measured on an
/// iPhone 16 Pro Max, 27/12). So the tones are taken from the pictures: those
/// of the last frame before the change, given to the frames of now.
///
/// The light says only when. While it changes the scene has no time to, and
/// what is different is the change; once it is still what is different is the
/// scene, and the left shows it live, with the curves it has.
struct ToneKeeper: Sendable {
    /// Frames after the last change: the iPhone's own tones arrive a little later.
    static let settling = 20

    private var before: ToneHistogram?
    private var last: ToneHistogram?
    private var light: SensorLight?
    private var curves: ToneCurves?
    private var still = 0

    /// - Returns: what to do to the left half; `nil` = nothing changed.
    mutating func see(_ seen: ToneHistogram, _ change: LightChange) -> ToneCurves? {
        defer { last = seen }
        still += 1
        // A value that cannot be read says nothing new.
        let isSame = change.isSame ?? (curves == nil)
        if isSame {
            // The scene may move before the finger does; but not the tones of
            // a change that has only just been undone.
            if before == nil || still > Self.settling { before = seen }
            (curves, light) = (nil, change.now)
            return nil
        }
        if change.now.isReadable, light.map(change.now.isFar) ?? true {
            // Again, after a pause: from what the left was showing.
            if still > Self.settling, let curves, let last { before = last.through(curves) }
            (still, light) = (0, change.now)
        }
        if still <= Self.settling || curves == nil { curves = ToneCurves(from: seen, to: before ?? seen) }
        return curves
    }
}
