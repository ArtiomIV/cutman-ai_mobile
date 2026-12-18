import Foundation

/// The one JSON configuration of the protocol (PROTOCOL.md § 2), shared by
/// the client and the tests.
///
/// - times: UTC, whole seconds, `Z` (`2026-12-19T21:30:00Z`): `.iso8601`;
/// - keys: every model spells its snake_case keys in its `CodingKeys`, so no
///   key strategy is applied here;
/// - unknown response keys are ignored (the server may add keys in v1).
///
/// New coders on every call: `JSONEncoder`/`JSONDecoder` are reference types
/// and the client is used from many tasks.
public enum ProtocolJSON {
    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
