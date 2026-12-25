import Foundation

/// Takes, tests and the camera write from their own queues.
private let writing = NSLock()

/// The last failures of one kind, in a file on the phone.
public struct FailureLog<Entry: Codable & Sendable>: Sendable {
    static var most: Int { 20 }

    let file: URL

    /// The oldest first.
    var all: [Entry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Entry].self, from: Data(contentsOf: file))) ?? []
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    public func add(_ failure: Entry) {
        writing.withLock {
            try? Self.encoder.encode((all + [failure]).suffix(Self.most)).write(to: file, options: .atomic)
        }
    }
}
