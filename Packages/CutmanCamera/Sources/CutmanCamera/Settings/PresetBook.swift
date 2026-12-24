import Foundation

public struct CameraPreset: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    public var settings: CameraSettings
}

public enum PresetError: Error, Sendable, Equatable {
    case emptyName
    case nameTaken
    case notFound
}

/// The settings in use and the saved presets. The first are kept at every
/// change; a preset changes only when the operator presses a button. A value:
/// whoever owns it writes it to disk after each change.
public struct PresetBook: Codable, Sendable, Equatable {
    /// What «Annulla» brings back after a change of preset.
    public struct Undo: Sendable, Equatable {
        let settings: CameraSettings
        let activeID: UUID?
    }

    public var current: CameraSettings
    public private(set) var activeID: UUID?
    public private(set) var presets: [CameraPreset]

    public init(current: CameraSettings = CameraSettings()) {
        self.current = current
        activeID = nil
        presets = []
    }

    /// One preset that cannot be read does not lose the others. The settings
    /// in use are tried first: with neither key it is not a book.
    public init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        guard saved.contains(.current) || saved.contains(.presets) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a book"))
        }
        current = saved.tolerant(.current, CameraSettings())
        let presets: [CameraPreset] = saved.readable(.presets)
        self.presets = presets
        let id: UUID? = saved.tolerant(.activeID, nil)
        activeID = presets.contains { $0.id == id } ? id : nil
    }

    public var active: CameraPreset? {
        presets.first { $0.id == activeID }
    }

    /// The asterisk.
    public var isModified: Bool {
        active.map { $0.settings != current } ?? false
    }

    /// «Nuovo preset»: from the settings in use, and it becomes the active one.
    @discardableResult
    public mutating func create(named name: String) throws(PresetError) -> CameraPreset {
        let preset = CameraPreset(id: UUID(), name: try freeName(name, except: nil), settings: current)
        presets.append(preset)
        activeID = preset.id
        return preset
    }

    /// «Salva nel preset».
    public mutating func saveToActive() throws(PresetError) {
        presets[try index(of: activeID)].settings = current
    }

    /// «Torna al preset».
    public mutating func revert() throws(PresetError) {
        current = presets[try index(of: activeID)].settings
    }

    /// Applies at once. Returns the way back when unsaved changes were left.
    public mutating func select(_ id: UUID) throws(PresetError) -> Undo? {
        let target = presets[try index(of: id)]
        let undo = isModified ? Undo(settings: current, activeID: activeID) : nil
        current = target.settings
        activeID = id
        return undo
    }

    public mutating func undo(_ undo: Undo) {
        current = undo.settings
        // The preset may have been deleted in the meantime.
        activeID = presets.contains { $0.id == undo.activeID } ? undo.activeID : nil
    }

    public mutating func rename(_ id: UUID, to name: String) throws(PresetError) {
        let position = try index(of: id)
        presets[position].name = try freeName(name, except: id)
    }

    @discardableResult
    public mutating func duplicate(_ id: UUID) throws(PresetError) -> CameraPreset {
        let position = try index(of: id)
        let source = presets[position]
        var number = 2
        while isTaken("\(source.name) \(number)", except: nil) { number += 1 }
        let copy = CameraPreset(id: UUID(), name: "\(source.name) \(number)", settings: source.settings)
        presets.insert(copy, at: position + 1)
        return copy
    }

    /// The settings in use stay as they are.
    public mutating func delete(_ id: UUID) throws(PresetError) {
        presets.remove(at: try index(of: id))
        if activeID == id { activeID = nil }
    }

    /// Who to name before a LUT is deleted. The presets keep its id: they
    /// show «LUT eliminato» and record without a LUT.
    public func presets(usingLUT id: String) -> [CameraPreset] {
        presets.filter { $0.settings.lutID == id }
    }

    private func index(of id: UUID?) throws(PresetError) -> Int {
        guard let position = presets.firstIndex(where: { $0.id == id }) else { throw .notFound }
        return position
    }

    private func freeName(_ name: String, except id: UUID?) throws(PresetError) -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw .emptyName }
        guard !isTaken(clean, except: id) else { throw .nameTaken }
        return clean
    }

    private func isTaken(_ name: String, except id: UUID?) -> Bool {
        presets.contains { $0.id != id && $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
    }
}
