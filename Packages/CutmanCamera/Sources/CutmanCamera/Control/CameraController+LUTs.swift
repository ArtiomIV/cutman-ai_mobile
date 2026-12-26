import Foundation

/// What deleting a LUT did, for the message.
public struct LUTDeletion: Sendable, Equatable {
    public var name: String
    /// It was in use: the camera went to «Nessuno».
    public var wasInUse: Bool
}

/// The library from the screens: the disk is never touched on the main thread.
extension CameraController {
    /// The name to show for `CameraSettings.lutID`: «Nessuno», the LUT's, or
    /// «LUT eliminato».
    public func lutName(_ id: String?) -> String {
        guard let id else { return LUTLibrary.noneName }
        return luts.first { $0.id == id }?.name ?? LUTLibrary.deletedName
    }

    /// The presets to name before deleting a LUT.
    public func presets(usingLUT id: String) -> [CameraPreset] { book.presets(usingLUT: id) }

    /// Reads a file chosen in File; nothing is saved, the LUT in use stays.
    public func readLUT(_ url: URL) async throws(LUTError) -> CubeLUT {
        try await Self.onDisk { () throws(LUTError) in try LUTLibrary.read(url) }
    }

    /// The name to propose in «Importa LUT».
    public func proposedName(forFile url: URL) -> String {
        environment.library?.freeName(from: url.lastPathComponent) ?? url.deletingPathExtension().lastPathComponent
    }

    /// The name to propose in «Crea il tuo LUT».
    public var proposedNameForCreatedLUT: String { environment.library?.nextCreatedName ?? String(localized: "Il mio") + " 1" }

    /// «Importa e usa», «Salva e usa».
    /// - Returns: the new LUT. It is in use unless the camera refused it
    ///   (`book.current.lutID` says).
    @discardableResult
    public func saveLUT(
        _ table: CubeLUT, named name: String, origin: LUTItem.Origin, use: Bool = true
    ) async throws(LUTError) -> LUTItem {
        let library = try library
        let now = environment.now()
        let item = try await Self.onDisk { () throws(LUTError) in
            try library.add(table, named: name, origin: origin, at: now)
        }
        readLUTs()
        if use {
            await change {
                $0.lutID = item.id
                $0.lutIntensity = 1
            }
        }
        return item
    }

    public func renameLUT(_ id: String, to name: String) async throws(LUTError) {
        let library = try library
        try await Self.onDisk { () throws(LUTError) in try library.rename(id, to: name) }
        readLUTs()
    }

    @discardableResult
    public func duplicateLUT(_ id: String) async throws(LUTError) -> LUTItem {
        let library = try library
        let now = environment.now()
        let copy = try await Self.onDisk { () throws(LUTError) in try library.duplicate(id, at: now) }
        readLUTs()
        return copy
    }

    /// The presets that use it keep its id: they say «LUT eliminato» and
    /// record without a LUT.
    public func deleteLUT(_ id: String) async throws(LUTError) -> LUTDeletion {
        let library = try library
        let name = lutName(id)
        try await Self.onDisk { () throws(LUTError) in try library.delete(id) }
        readLUTs()
        pictures.forget(id)
        let wasInUse = book.current.lutID == id
        if wasInUse { await change { $0.lutID = nil } }
        return LUTDeletion(name: name, wasInUse: wasInUse)
    }

    /// A `.cube` to share, in a folder of its own; delete the folder when done.
    public func exportLUT(_ id: String) async throws(LUTError) -> URL {
        let library = try library
        return try await Self.onDisk { () throws(LUTError) in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lut-\(UUID().uuidString)")
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
                throw .cannotWrite
            }
            return try library.export(id, to: folder)
        }
    }

    private var library: LUTLibrary {
        get throws(LUTError) {
            guard let library = environment.library else { throw .cannotWrite }
            return library
        }
    }

    @discardableResult
    private nonisolated static func onDisk<Value: Sendable>(
        _ work: @escaping @Sendable () throws(LUTError) -> Value
    ) async throws(LUTError) -> Value {
        let result = await Task.detached(priority: .userInitiated) { () -> Result<Value, LUTError> in
            do throws(LUTError) {
                return .success(try work())
            } catch {
                return .failure(error)
            }
        }.value
        return try result.get()
    }
}
