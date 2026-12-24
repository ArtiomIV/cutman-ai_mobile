import SwiftUI

extension Path {
    /// The path data of an SVG, as the approved drawings have it. Only what
    /// they use: M L H V C S Q A Z, absolute or relative, arcs of a circle.
    init(svg data: String) {
        self.init()
        var reader = SVGReader(data)
        var lastCurveControl: CGPoint?
        while var command = reader.command() {
            repeat {
                lastCurveControl = add(command, from: &reader, after: lastCurveControl)
                // More numbers without a letter: the command again, but
                // a «move» goes on as a line.
                if command == "M" { command = "L" }
                if command == "m" { command = "l" }
            } while reader.hasNumber()
        }
    }

    /// Adds one command; returns the control point an `S` would mirror.
    private mutating func add(_ command: Character, from reader: inout SVGReader, after control: CGPoint?) -> CGPoint? {
        let start = currentPoint ?? .zero
        let origin = command.isLowercase ? start : .zero
        func point() -> CGPoint {
            let x = reader.number()
            return CGPoint(x: origin.x + x, y: origin.y + reader.number())
        }
        switch command.uppercased() {
        case "M": move(to: point())
        case "L": addLine(to: point())
        case "H": addLine(to: CGPoint(x: origin.x + reader.number(), y: start.y))
        case "V": addLine(to: CGPoint(x: start.x, y: origin.y + reader.number()))
        case "Q":
            let middle = point()
            addQuadCurve(to: point(), control: middle)
        case "C", "S":
            let first = command.uppercased() == "C" ? point() : control.map { start.mirror(of: $0) } ?? start
            let second = point()
            addCurve(to: point(), control1: first, control2: second)
            return second
        case "A":
            let radius = reader.number()
            _ = (reader.number(), reader.number())  // The other radius (equal) and the rotation (no effect on a circle).
            let isLarge = reader.number() == 1
            let isClockwise = reader.number() == 1
            addArc(from: start, to: point(), radius: radius, isLarge: isLarge, isClockwise: isClockwise)
        case "Z": closeSubpath()
        default: preconditionFailure("SVG command not supported: \(command)")
        }
        return nil
    }

    private mutating func addArc(from start: CGPoint, to end: CGPoint, radius: CGFloat, isLarge: Bool, isClockwise: Bool) {
        let chord = CGVector(dx: end.x - start.x, dy: end.y - start.y)
        let length = hypot(chord.dx, chord.dy)
        guard length > 0 else { return }
        // Too small to reach the end: SVG grows it to a half circle.
        let radius = max(radius, length / 2)
        let height = (radius * radius - length * length / 4).squareRoot() * (isLarge == isClockwise ? -1 : 1)
        let center = CGPoint(
            x: (start.x + end.x) / 2 - chord.dy / length * height,
            y: (start.y + end.y) / 2 + chord.dx / length * height)
        let from = atan2(start.y - center.y, start.x - center.x)
        var sweep = atan2(end.y - center.y, end.x - center.x) - from
        if isClockwise, sweep < 0 { sweep += 2 * .pi }
        if !isClockwise, sweep > 0 { sweep -= 2 * .pi }
        addRelativeArc(center: center, radius: radius, startAngle: .radians(from), delta: .radians(sweep))
    }
}

extension CGPoint {
    /// The point on the other side of this one.
    fileprivate func mirror(of other: CGPoint) -> CGPoint {
        CGPoint(x: 2 * x - other.x, y: 2 * y - other.y)
    }
}

/// Letters and numbers of a path; numbers may touch («1-11.6», «q.6»).
private struct SVGReader {
    private var rest: Substring

    init(_ text: String) {
        rest = text[...]
    }

    mutating func command() -> Character? {
        skipSeparators()
        return rest.popFirst()
    }

    mutating func hasNumber() -> Bool {
        skipSeparators()
        return rest.first.map { !$0.isLetter } ?? false
    }

    mutating func number() -> CGFloat {
        skipSeparators()
        var end = rest.startIndex
        var hasPoint = false
        while end < rest.endIndex {
            let character = rest[end]
            let isSign = character == "-" && end == rest.startIndex
            let isPoint = character == "." && !hasPoint
            guard isSign || isPoint || character.isNumber else { break }
            hasPoint = hasPoint || isPoint
            end = rest.index(after: end)
        }
        guard let value = Double(rest[..<end]) else { preconditionFailure("SVG number expected: \(rest)") }
        rest = rest[end...]
        return value
    }

    private mutating func skipSeparators() {
        rest = rest.drop { $0 == " " || $0 == "," }
    }
}
