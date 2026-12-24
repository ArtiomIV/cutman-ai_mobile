import Foundation

/// Why a `.cube` file was refused.
public enum CubeError: Error, Sendable, Equatable {
    case tooLarge
    case notText
    case oneDimensional
    case missingSize
    /// Outside 2...65 points per side.
    case unsupportedSize(Int)
    case badDomain
    case badLine(Int)
    case wrongCount(expected: Int, found: Int)
}

/// A 3D colour table. Rec.709 in and out, values 0...1; red changes fastest,
/// as in the `.cube` files.
public struct CubeLUT: Sendable, Equatable {
    public static let sizes = 2...65
    public static let maxFileBytes = 20 * 1000 * 1000
    /// Side of the tables the app creates.
    public static let createdSize = 33

    public let size: Int
    public let domainMin: SIMD3<Float>
    public let domainMax: SIMD3<Float>
    public let entries: [SIMD3<Float>]

    init(size: Int, domainMin: SIMD3<Float>, domainMax: SIMD3<Float>, entries: [SIMD3<Float>]) {
        self.size = size
        self.domainMin = domainMin
        self.domainMax = domainMax
        self.entries = entries
    }

    /// A table computed from a colour function.
    public init(size: Int = CubeLUT.createdSize, _ transform: (SIMD3<Float>) -> SIMD3<Float>) {
        precondition(Self.sizes.contains(size))
        let last = Float(size - 1)
        var entries: [SIMD3<Float>] = []
        entries.reserveCapacity(size * size * size)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let color = SIMD3(Float(r), Float(g), Float(b)) / last
                    entries.append(transform(color).clamped(lowerBound: .zero, upperBound: .one))
                }
            }
        }
        self.init(size: size, domainMin: .zero, domainMax: .one, entries: entries)
    }

    // MARK: - File

    /// Reads a file from outside: every line is checked, nothing is guessed.
    public init(cube data: Data) throws(CubeError) {
        guard data.count <= Self.maxFileBytes else { throw .tooLarge }
        // Text has no zero bytes (and UTF-16 is not a `.cube`).
        guard !data.contains(0) else { throw .notText }
        var lines = Lines(data)
        var size: Int?
        var low = SIMD3<Float>.zero
        var high = SIMD3<Float>.one
        var entries: [SIMD3<Float>] = []
        var number = 0
        // One line at a time: a file of nothing but line breaks costs nothing.
        while let raw = lines.next() {
            number += 1
            let words = raw.split(whereSeparator: \.isWhitespace)
            guard let first = words.first, !first.hasPrefix("#") else { continue }
            switch first {
            case "TITLE":
                continue
            case "LUT_1D_SIZE", "LUT_1D_INPUT_RANGE":
                throw .oneDimensional
            case "LUT_3D_SIZE":
                guard words.count == 2, size == nil, let value = Int(words[1]) else { throw .badLine(number) }
                guard Self.sizes.contains(value) else { throw .unsupportedSize(value) }
                size = value
                entries.reserveCapacity(value * value * value)
            case "DOMAIN_MIN":
                guard let value = Self.triple(words.dropFirst()) else { throw .badLine(number) }
                low = value
            case "DOMAIN_MAX":
                guard let value = Self.triple(words.dropFirst()) else { throw .badLine(number) }
                high = value
            case "LUT_3D_INPUT_RANGE":
                guard words.count == 3, let from = Self.number(words[1]), let to = Self.number(words[2]) else {
                    throw .badLine(number)
                }
                low = SIMD3(repeating: from)
                high = SIMD3(repeating: to)
            default:
                guard let entry = Self.triple(words[...]) else { throw .badLine(number) }
                guard let size else { throw .missingSize }
                // Stop at the first line too many: the rest is not read.
                guard entries.count < size * size * size else {
                    throw .wrongCount(expected: size * size * size, found: entries.count + 1)
                }
                entries.append(entry.clamped(lowerBound: .zero, upperBound: .one))
            }
        }
        guard let size else { throw .missingSize }
        guard entries.count == size * size * size else {
            throw .wrongCount(expected: size * size * size, found: entries.count)
        }
        guard low.x < high.x, low.y < high.y, low.z < high.z else { throw .badDomain }
        self.init(size: size, domainMin: low, domainMax: high, entries: entries)
    }

    /// The lines of a file, ended by `\n`, `\r\n` or `\r`.
    private struct Lines {
        /// A line of numbers is far shorter; the rest of a long one is cut.
        static let longest = 512
        private let bytes: [UInt8]
        private var at = 0

        init(_ data: Data) {
            bytes = [UInt8](data)
            // The mark some editors put before UTF-8.
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { at = 3 }
        }

        mutating func next() -> String? {
            guard at < bytes.count else { return nil }
            var end = at
            while end < bytes.count, bytes[end] != 10, bytes[end] != 13 { end += 1 }
            let line = String(decoding: bytes[at..<min(end, at + Self.longest)], as: UTF8.self)
            at = end + 1
            if end + 1 < bytes.count, bytes[end] == 13, bytes[end + 1] == 10 { at += 1 }
            return line
        }
    }

    private static func number(_ word: Substring) -> Float? {
        guard let value = Float(word), value.isFinite else { return nil }
        return value
    }

    private static func triple(_ words: ArraySlice<Substring>) -> SIMD3<Float>? {
        guard words.count == 3 else { return nil }
        let values = words.compactMap(number)
        return values.count == 3 ? SIMD3(values[0], values[1], values[2]) : nil
    }

    /// The `.cube` text, to export a LUT made in the app.
    public func cubeFile(title: String) -> Data {
        // A quote or a line break would end the title early.
        let clean = String(title.map { $0 == "\"" || $0.isNewline ? " " : $0 })
        var text = "TITLE \"\(clean)\"\nLUT_3D_SIZE \(size)\n"
        text += "DOMAIN_MIN \(domainMin.x) \(domainMin.y) \(domainMin.z)\n"
        text += "DOMAIN_MAX \(domainMax.x) \(domainMax.y) \(domainMax.z)\n"
        for entry in entries { text += "\(entry.x) \(entry.y) \(entry.z)\n" }
        return Data(text.utf8)
    }

    // MARK: - Colour

    /// The exact value (trilinear), the reference for what the GPU does.
    public func color(for input: SIMD3<Float>) -> SIMD3<Float> {
        let unit = ((input - domainMin) / (domainMax - domainMin)).clamped(lowerBound: .zero, upperBound: .one)
        let position = unit * Float(size - 1)
        let base = position.rounded(.down)
        let f = position - base
        func at(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Float> {
            let x = min(Int(base.x) + r, size - 1)
            let y = min(Int(base.y) + g, size - 1)
            let z = min(Int(base.z) + b, size - 1)
            return entries[x + size * (y + size * z)]
        }
        func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }
        let near = mix(mix(at(0, 0, 0), at(1, 0, 0), f.x), mix(at(0, 1, 0), at(1, 1, 0), f.x), f.y)
        let far = mix(mix(at(0, 0, 1), at(1, 0, 1), f.x), mix(at(0, 1, 1), at(1, 1, 1), f.x), f.y)
        return mix(near, far, f.z)
    }
}
