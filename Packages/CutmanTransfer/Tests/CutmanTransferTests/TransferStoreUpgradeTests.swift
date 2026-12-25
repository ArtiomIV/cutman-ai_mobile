import CutmanProtocol
import Foundation
import SQLite3
import SwiftData
import Testing

@testable import CutmanTransfer

/// `Fixtures/queue-5691606`: written on the iPhone simulator by the code of
/// commit 5691606, the build in use when `stopCodeRaw` came, with one item per
/// state and every optional field both empty and filled. `queue.txt` is what
/// that build read back from it. `killed/` is the same queue taken while the
/// app still had it open: the last changes are only in SQLite's journal, as
/// after iOS killed it.
///
/// Never write the old store here from a copy of the old `@Model`. Two models
/// with one entity name in a process are mixed up by SwiftData: the parallel
/// tests died on "Cannot find stopCodeRaw" (T16.38).
@Suite("A queue saved by the version before the regia's code")
struct TransferStoreUpgradeTests {
    private static let written = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/queue-5691606")

    /// A copy of the old store, to open and change.
    private static func oldStore(_ variant: String, in folder: TemporaryFolder) throws -> URL {
        let from = written.appendingPathComponent(variant)
        for name in try FileManager.default.contentsOfDirectory(atPath: from.path) where name.hasPrefix("queue.store") {
            try FileManager.default.copyItem(
                at: from.appendingPathComponent(name), to: folder.url.appendingPathComponent(name))
        }
        return folder.url.appendingPathComponent("queue.store")
    }

    private static func open(_ url: URL) throws -> TransferStore {
        TransferStore(modelContainer: try TransferStore.makeContainer(url: url))
    }

    /// If the file had the new column already, or missed another one, the
    /// tests below would not be about the change of T16.36.
    @Test("the old store is the same table, without the new column", arguments: ["", "killed"])
    func onlyTheCodeIsNew(variant: String) throws {
        let folder = TemporaryFolder()
        let columns = try Self.columns(of: "ZTRANSFERRECORD", at: Self.oldStore(variant, in: folder))
        let now = try #require(Schema([TransferRecord.self]).entities.first)
        #expect(now.name == "TransferRecord")
        let missing = now.attributesByName.keys.filter { !columns.contains("Z" + $0.uppercased()) }
        #expect(missing == ["stopCodeRaw"])
        #expect(now.attributesByName["stopCodeRaw"]?.isOptional == true, "no value needed for the old items")
    }

    @Test("it opens, and nothing in the queue is lost or changed", arguments: ["", "killed"])
    func nothingIsLost(variant: String) async throws {
        let expected = try String(contentsOf: Self.written.appendingPathComponent("queue.txt"), encoding: .utf8)
        let folder = TemporaryFolder()
        let url = try Self.oldStore(variant, in: folder)
        for launch in 1...2 {
            let store = try Self.open(url)
            let items = try await store.items()
            #expect(items.count == 9, "launch \(launch)")
            #expect(Self.lines(items) == expected, "launch \(launch)")
            #expect(items.allSatisfy { $0.stopCode == nil }, "no code is made up for an old item")
            // The videos are still recognised: not queued a second time (only a
            // cancelled one may be, by rule).
            for item in items where item.state != .cancelled {
                let again = NewTransfer(
                    recordingID: item.recordingID, assetID: "x", originalName: "x.MOV", creationDate: nil,
                    expectedSize: nil, automatic: true)
                #expect(try await store.enqueue(again).id == item.id, "\(item.recordingID)")
            }
            #expect(try await store.items().count == items.count)
        }
    }

    @Test("the old items go on, and a new stop keeps its code, after another launch too", arguments: ["", "killed"])
    func goesOn(variant: String) async throws {
        let folder = TemporaryFolder()
        let url = try Self.oldStore(variant, in: folder)
        let refused: UUID
        let sending: UUID
        do {
            let store = try Self.open(url)
            let items = try await store.items()
            refused = try #require(items.first { $0.recordingID == "pk1-refused" }).id
            sending = try #require(items.first { $0.recordingID == "pk1-sending" }).id
            #expect(try await store.update(refused, event: .reprepare).state == .toPrepare)
            var patch = TransferPatch()
            patch.stopMessage = "Richiesta non valida: aggiorna l'app."
            patch.stopCode = .validationError
            try await store.update(sending, event: .stop(.refused), patch)
        }
        let reopened = try Self.open(url)
        let stopped = try #require(try await reopened.item(sending))
        #expect(stopped.state == .stopped && stopped.stopReason == .refused)
        #expect(stopped.stopCode == .validationError)
        #expect(stopped.stopMessage == "Richiesta non valida: aggiorna l'app.")
        #expect(try await reopened.item(refused)?.state == .toPrepare)
        #expect(try await reopened.items().count == 9)
    }

    /// Every field but the new one, as the old build wrote `queue.txt`.
    private static func lines(_ items: [TransferItem]) -> String {
        items.map { item in
            Mirror(reflecting: item).children.filter { $0.label != "stopCode" }.map { child in
                let field = Mirror(reflecting: child.value)
                let value: Any? = field.displayStyle == .optional ? field.children.first?.value : child.value
                let text =
                    switch value {
                    case nil: "nil"
                    case let date as Date: "date \(date.timeIntervalSince1970)"
                    case let some?: "\(some)"
                    }
                return "\(child.label ?? "?") = \(text)"
            }.joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n"
    }

    /// The table as SQLite has it, read without SwiftData (which would add
    /// the new column by opening it).
    private static func columns(of table: String, at url: URL) throws -> Set<String> {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try #require(sqlite3_prepare_v2(database, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK)
        var names: Set<String> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = sqlite3_column_text(statement, 1) { names.insert(String(cString: name)) }
        }
        return names
    }
}
