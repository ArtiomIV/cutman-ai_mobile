import Foundation

/// Saved settings outlive the version that wrote them. A key that is missing,
/// or whose value this version does not know, takes the default; it never
/// makes the rest unreadable.
extension KeyedDecodingContainer {
    func tolerant<Value: Decodable>(_ key: Key, _ fallback: Value) -> Value {
        (try? decodeIfPresent(Value.self, forKey: key)) ?? fallback
    }

    /// The elements that can be read, in order.
    func readable<Element: Decodable>(_ key: Key) -> [Element] {
        tolerant(key, [Readable<Element>]()).compactMap(\.value)
    }

    /// The entries that can be read.
    func readable<Element: Decodable>(_ key: Key) -> [String: Element] {
        tolerant(key, [String: Readable<Element>]()).compactMapValues(\.value)
    }
}

/// An element that is `nil` instead of an error.
private struct Readable<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}
