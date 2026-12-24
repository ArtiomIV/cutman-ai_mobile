import Foundation

/// The names the operator gives, and those the app proposes.
enum Names {
    static func same(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: .caseInsensitive) == .orderedSame
    }

    /// «Preset 4»: the first number, from `start` on, that is free.
    static func numbered(_ base: String, from start: Int, isTaken: (String) -> Bool) -> String {
        var number = start
        while isTaken("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }

    /// `base` itself when it is free, else «base 2», «base 3»... inside `limit`.
    /// - Parameter always: a number also when `base` is free.
    static func free(_ base: String, limit: Int, always: Bool = false, isTaken: (String) -> Bool) -> String {
        let whole = String(base.prefix(limit)).trimmingCharacters(in: .whitespaces)
        if !always, !isTaken(whole) { return whole }
        var number = 2
        while true {
            let tail = " \(number)"
            let name = whole.prefix(limit - tail.count).trimmingCharacters(in: .whitespaces) + tail
            if !isTaken(name) { return name }
            number += 1
        }
    }
}
