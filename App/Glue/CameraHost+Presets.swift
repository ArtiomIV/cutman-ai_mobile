import CutmanCamera
import Foundation

/// The presets on the screens (T16.26): a tap puts one in use at once, and one
/// changes only when the operator says so.
extension CameraHost {
    /// The tool, to VoiceOver.
    var presetSpoken: String {
        guard let book = controller?.book, let active = book.active else { return String(localized: "Nessuno") }
        return active.name + (book.isModified ? String(localized: ", modificato") : "")
    }

    func use(_ preset: CameraPreset) async {
        guard let controller else { return }
        let before = controller.book.active?.name
        do {
            let result = try await controller.selectPreset(preset.id)
            guard result.isApplied else { return showRefusal() }
            let title = String(localized: "«\(preset.name)» in uso")
            if let undo = result.undo {
                let detail =
                    before.map { String(localized: "Le modifiche fatte su «\($0)» non sono salvate.") }
                    ?? String(localized: "I valori di prima non erano in un preset.")
                offer(undo, CameraNotice(tone: .good, title: title, detail: detail, action: .undo))
            } else if let undo = pendingUndo {
                // One more while «Annulla» is there: it still brings back the
                // values nobody saved.
                offer(undo, CameraNotice(tone: .good, title: title, detail: undoNotice?.detail, action: .undo))
            } else {
                answer(CameraNotice(tone: .good, title: title, detail: nil))
            }
        } catch {
            answer(CameraNotice(tone: .bad, title: String(localized: "Non cambiato"), detail: error.explanation(for: preset.name)))
        }
    }

    /// «Annulla».
    func undoPreset() async {
        guard let undo = pendingUndo else { return }
        withdrawUndo()
        if await controller?.undoPreset(undo) == true {
            answer(CameraNotice(tone: .good, title: String(localized: "Tornano i valori di prima"), detail: nil))
        } else {
            showRefusal()
        }
    }

    /// «Salva nel preset».
    func savePreset() async {
        guard let controller, let active = controller.book.active else { return }
        await preset(String(localized: "Preset «\(active.name)» aggiornato"), about: active.name) { try $0.saveToActive() }
    }

    /// «Ripristina», and «Torna al preset».
    func restore(_ origin: PresetBook.Origin) async {
        guard let controller else { return }
        // The last value of a slider is one of those «Annulla» brings back.
        await slid()
        do {
            let result = try await controller.restore(origin)
            guard result.isApplied else { return showRefusal() }
            let title = String(localized: "Valori ripristinati")
            if let undo = result.undo {
                offer(undo, CameraNotice(tone: .good, title: title, action: .undo))
            } else {
                answer(CameraNotice(tone: .good, title: title))
            }
        } catch {
            answer(CameraNotice(tone: .bad, title: String(localized: "Non cambiato"), detail: error.explanation(for: "")))
        }
    }

    func duplicate(preset: CameraPreset) async {
        await self.preset(String(localized: "«\(preset.name)» duplicato"), about: preset.name) { _ = try $0.duplicate(preset.id) }
    }

    func delete(preset: CameraPreset) async {
        await self.preset(String(localized: "Preset «\(preset.name)» eliminato"), about: preset.name) { try $0.delete(preset.id) }
    }

    /// - Returns: the reason it was not renamed; `nil` = done.
    func rename(preset: CameraPreset, to name: String) async -> String? {
        await refused(name) { try $0.rename(preset.id, to: name) }
            ?? said(CameraNotice(tone: .good, title: String(localized: "Preset rinominato"), detail: nil))
    }

    /// «Nuovo preset», from the values of now. It is the one in use.
    /// - Returns: the reason it was not saved; `nil` = done.
    func createPreset(named name: String) async -> String? {
        await refused(name) { _ = try $0.create(named: name) }
            ?? said(
                CameraNotice(
                    tone: .good, title: String(localized: "Preset «\(controller?.book.active?.name ?? name)» salvato"), detail: String(localized: "È quello in uso.")))
    }

    /// «Nuovo preset» on the camera: the card covers it, so not while
    /// recording.
    func askNewPreset() {
        guard !isRecording, !isStarting else {
            show(
                CameraNotice(
                    tone: .warning, title: String(localized: "Non adesso"), detail: String(localized: "Mentre registri non si crea un preset. Ferma la ripresa e riprova.")))
            return
        }
        panel = nil
        card = .newPreset
    }

    // MARK: - Inside

    private func said(_ notice: CameraNotice) -> String? {
        answer(notice)
        return nil
    }

    private func refused(_ name: String, _ edit: (inout PresetBook) throws -> Void) async -> String? {
        do {
            guard try await controller?.use(edit) == true else {
                return controller?.refusal?.text ?? String(localized: "La fotocamera non ha accettato questa scelta.")
            }
            return nil
        } catch {
            return (error as? PresetError)?.explanation(for: name) ?? error.localizedDescription
        }
    }

    private func preset(_ done: String, about name: String, _ edit: (inout PresetBook) throws -> Void) async {
        if let reason = await refused(name, edit) {
            answer(CameraNotice(tone: .bad, title: String(localized: "Non cambiato"), detail: reason))
        } else {
            answer(CameraNotice(tone: .good, title: done, detail: nil))
        }
    }
}
