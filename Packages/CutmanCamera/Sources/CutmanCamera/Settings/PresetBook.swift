import Foundation

public struct CameraPreset: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    public var settings: CameraSettings
}

public enum PresetError: Error, Sendable, Equatable {
    case emptyName
    /// Longer than `PresetBook.maxNameLength`.
    case nameTooLong
    case nameTaken
    case notFound

    /// The reason, for the operator.
    public func explanation(for name: String) -> String {
        switch self {
        case .emptyName: String(localized: "Scrivi un nome.")
        case .nameTooLong: String(localized: "Il nome è troppo lungo: al massimo \(String(PresetBook.maxNameLength)) caratteri.")
        case .nameTaken: String(localized: "C'è già un preset «\(name)». Scegli un altro nome.")
        case .notFound: String(localized: "Il preset non c'è più.")
        }
    }
}

/// The settings in use and the saved presets. The first are kept at every
/// change; a preset changes only when the operator presses a button. A value:
/// whoever owns it writes it to disk after each change.
public struct PresetBook: Codable, Sendable, Equatable {
    /// What «Annulla» brings back after a change of preset, or a `restore`.
    public struct Undo: Sendable, Equatable {
        let settings: CameraSettings
        let activeID: UUID?
    }

    /// Whose values `restore` puts back.
    public enum Origin: Sendable, Hashable {
        /// The preset in use, as it was saved.
        case preset
        /// The app, before anything was chosen.
        case app
    }

    public static let maxNameLength = 40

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

    /// See `CameraSettings.finite`.
    var finite: PresetBook {
        var clean = self
        clean.current = current.finite
        for index in clean.presets.indices { clean.presets[index].settings = presets[index].settings.finite }
        return clean
    }

    public var active: CameraPreset? {
        presets.first { $0.id == activeID }
    }

    /// The asterisk.
    public var isModified: Bool {
        active.map { !$0.settings.isSame(as: current) } ?? false
    }

    /// «Nuovo preset»: from the settings in use, and it becomes the active one.
    @discardableResult
    public mutating func create(named name: String) throws(PresetError) -> CameraPreset {
        let preset = CameraPreset(id: UUID(), name: try freeName(name, except: nil), settings: current)
        presets.append(preset)
        activeID = preset.id
        return preset
    }

    /// The name «Nuovo preset» proposes: with three presets, «Preset 4».
    public var proposedName: String {
        Names.numbered("Preset", from: presets.count + 1) { isTaken($0, except: nil) }
    }

    /// What is different now from the preset in use; empty without one.
    public func differences(lutName: (String?) -> String) -> [SettingDifference] {
        active.map { current.differences(from: $0.settings, lutName: lutName) } ?? []
    }

    /// «Salva nel preset».
    public mutating func saveToActive() throws(PresetError) {
        presets[try index(of: activeID)].settings = current
    }

    /// `nil` = the preset, with none in use.
    public func settings(of origin: Origin) -> CameraSettings? {
        switch origin {
        case .preset: active?.settings
        case .app: CameraSettings()
        }
    }

    /// «Ripristina» and «Torna al preset»: all the values in use, and no saved
    /// preset. Those of the app are of no preset: none is in use after it, or
    /// «Salva nel preset» would be one tap away from writing them over it.
    /// Returns the way back; `nil` = they were in use already, nothing changed.
    public mutating func restore(_ origin: Origin) throws(PresetError) -> Undo? {
        guard let target = settings(of: origin) else { throw .notFound }
        guard target != current else { return nil }
        let undo = Undo(settings: current, activeID: activeID)
        current = target
        if origin == .app { activeID = nil }
        return undo
    }

    /// Applies at once. Returns the way back when values no preset keeps were
    /// left.
    public mutating func select(_ id: UUID) throws(PresetError) -> Undo? {
        let target = presets[try index(of: id)]
        // Also those not in use now: nothing goes away without «Annulla».
        let isLost = current != (active ?? target).settings
        let undo = isLost ? Undo(settings: current, activeID: activeID) : nil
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
        let name = Names.free(source.name, limit: Self.maxNameLength, always: true) { isTaken($0, except: nil) }
        let copy = CameraPreset(id: UUID(), name: name, settings: source.settings)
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
        guard clean.count <= Self.maxNameLength else { throw .nameTooLong }
        guard !isTaken(clean, except: id) else { throw .nameTaken }
        return clean
    }

    private func isTaken(_ name: String, except id: UUID?) -> Bool {
        presets.contains { $0.id != id && Names.same($0.name, name) }
    }
}
