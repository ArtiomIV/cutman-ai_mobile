import CutmanCamera
import Foundation
import Observation

/// A `.cube` being read.
@MainActor
final class ReadingFile {
    let name: String
    fileprivate var work: Task<Void, Never>?

    fileprivate init(name: String) { self.name = name }
}

/// One coordinated reading that can be given up from another thread.
private final class FileReading: @unchecked Sendable {
    // @unchecked: `cancel` of the coordinator may come from any thread, and
    // `isCancelled` is touched only under `lock`.
    private let coordinator = NSFileCoordinator()
    private let lock = NSLock()
    private var isCancelled = false

    func cancel() {
        lock.withLock { isCancelled = true }
        coordinator.cancel()
    }

    func run(_ url: URL) -> Result<CubeLUT, LUTError> {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        var result = Result<CubeLUT, LUTError>.failure(.unreadable)
        guard !lock.withLock({ isCancelled }) else { return result }
        var problem: NSError?
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { local in
            guard !lock.withLock({ isCancelled }) else { return }
            do throws(LUTError) {
                result = .success(try LUTLibrary.read(local))
            } catch {
                result = .failure(error)
            }
        }
        return result
    }
}

/// «Importa LUT» (O17a): read, not saved yet.
@MainActor
@Observable
final class LUTImport {
    let table: CubeLUT
    var name: String
    /// Why it was not saved.
    fileprivate(set) var problem: String?
    fileprivate(set) var isSaving = false

    fileprivate init(table: CubeLUT, name: String) {
        self.table = table
        self.name = name
    }
}

/// The LUTs on the screens (T16.24): choosing, comparing, importing. The rules
/// are in CutmanCamera; here, what the operator sees of them.
extension CameraHost {
    // MARK: - In use

    /// `LUT · Caldo`; alone when there is none.
    var lutInUse: String? {
        guard let controller, let id = controller.book.current.lutID else { return nil }
        return controller.lutName(id)
    }

    /// The LUT chosen does not work, and the video goes without; `nil` = fine.
    var lutWarning: String? {
        guard let controller, let id = controller.book.current.lutID else { return nil }
        guard let item = controller.luts.first(where: { $0.id == id }) else { return String(localized: "non c'è più, si registra senza LUT") }
        return item.isDamaged ? String(localized: "non si può leggere, si registra senza LUT") : nil
    }

    func choose(lut id: String?) async {
        guard let controller, id != controller.book.current.lutID else { return }
        if let id, controller.luts.contains(where: { $0.id == id && $0.isDamaged }) {
            return answer(
                CameraNotice(
                    tone: .bad, title: String(localized: "Il LUT non si può usare"),
                    detail: LUTError.damagedFile.explanation(for: controller.lutName(id))))
        }
        await change { $0.lutID = id }
        // «Nessuno» has nothing to compare.
        if !controller.canCompareLUT { controller.compareLUT(false) }
    }

    var isComparing: Bool { controller?.comparison?.kind == .lut }

    /// «Confronta»: on, off, or why not.
    func toggleCompare() {
        guard let controller else { return }
        if isComparing {
            controller.compareLUT(false)
        } else if !controller.compareLUT(true) {
            show(
                CameraNotice(
                    tone: .warning, title: String(localized: "Niente da confrontare"),
                    detail: controller.compareOffText ?? String(localized: "La fotocamera non è pronta.")))
        }
    }

    /// A strip and a list may cross while one opens and the other closes.
    func showThumbnails(_ on: Bool, for viewer: String) {
        if on { thumbnailViewers.insert(viewer) } else { thumbnailViewers.remove(viewer) }
        controller?.showThumbnails(!thumbnailViewers.isEmpty)
    }

    /// Its colours, away from the main thread: the first time it is the disk.
    func sample(of id: String?) async {
        let library = library
        await samples.make(id) {
            id.flatMap { id in library?.table(id) ?? BuiltInLUT(rawValue: id)?.table }
        }
    }

    // MARK: - Import

    /// Why nothing new can be made now; `nil` = it can.
    var newLUTBlock: String? {
        if isRecording || isStarting { return String(localized: "Mentre registri non si aggiungono LUT. Ferma la ripresa e riprova.") }
        if access != .ready { return String(localized: "Serve il permesso Fotocamera: chiudi le impostazioni e dallo.") }
        return nil
    }

    /// «Importa un file .cube», on the camera.
    func pickLUT() {
        guard !explainBlock() else { return }
        isPickingLUT = true
    }

    func explainBlock() -> Bool {
        guard let reason = newLUTBlock else { return false }
        answer(CameraNotice(tone: .warning, title: String(localized: "Non adesso"), detail: reason))
        return true
    }

    /// The answer of the file picker, from the camera or from «Impostazioni ›
    /// LUT»: the rest is on the camera, over the live picture.
    func picked(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url): importLUT(url)
        case .failure:
            guard !explainBlock() else { return }
            goToCamera(with: .refused(String(localized: "iOS non ha dato il file. Prova a sceglierlo di nuovo.")))
        }
    }

    func importLUT(_ url: URL) {
        guard !explainBlock() else { return }
        let name = url.lastPathComponent
        // not translated: an extension
        guard url.pathExtension.lowercased() == "cube" else {
            goToCamera(with: .refused(String(localized: "«\(name)» non è un file .cube. Scegli un LUT 3D con questa estensione.")))
            return
        }
        let reading = ReadingFile(name: name)
        goToCamera(with: .reading(reading))
        reading.work = Task { [weak self] in
            let result = await Self.read(url)
            await self?.prepare()
            guard let self, case .reading(let now) = card, now === reading, let controller else { return }
            switch result {
            case .success(let table):
                card = .importing(LUTImport(table: table, name: controller.proposedName(forFile: url)))
                showCard()
            case .failure(let error): card = .refused(error.explanation(for: name))
            }
        }
    }

    /// The file may still be in iCloud: only a coordinated reading brings it,
    /// and that waits as long as it takes. So not on a thread of Swift's own,
    /// and a cancelled task lets the coordinator go.
    nonisolated static func read(_ url: URL) async -> Result<CubeLUT, LUTError> {
        let reading = FileReading()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: reading.run(url)) }
            }
        } onCancel: {
            reading.cancel()
        }
    }

    /// «Importa e usa».
    func saveImport() async {
        guard case .importing(let draft) = card, !draft.isSaving, let controller else { return }
        draft.isSaving = true
        defer { draft.isSaving = false }
        do {
            let item = try await controller.saveLUT(draft.table, named: draft.name, origin: .imported)
            dismissCard()
            sayInUse(item)
        } catch {
            draft.problem = error.explanation(for: draft.name)
        }
    }

    func sayInUse(_ item: LUTItem) {
        guard let controller else { return }
        let isInUse = controller.book.current.lutID == item.id
        show(
            CameraNotice(
                tone: isInUse ? .good : .warning,
                title: isInUse
                    ? String(localized: "LUT «\(item.name)» in uso")
                    : String(localized: "LUT «\(item.name)» salvato, non in uso"),
                detail: isInUse
                    ? item.origin == .imported ? String(localized: "È copiato nell'app: il file originale si può cancellare.") : nil
                    : controller.refusal?.text))
    }

    // MARK: - The card

    func goToCamera(with card: Card) {
        panel = nil
        model.sheet = nil
        self.card = card
    }

    /// «Annulla», «Chiudi»: the picture is whole again, nothing was saved.
    func dismissCard() {
        if case .reading(let file) = card { file.work?.cancel() }
        guard card != nil else { return }
        card = nil
        controller?.preview(nil as CubeLUT?)
    }

    /// The right half of the picture; again when the camera comes back.
    func showCard() {
        switch card {
        case .importing(let draft): controller?.preview(draft.table)
        case .creating(let draft): controller?.preview(draft.recipe, from: draft.baseID)
        default: break
        }
    }

    // MARK: - The list

    /// - Returns: the reason it was not renamed; `nil` = done.
    func rename(lut item: LUTItem, to name: String) async -> String? {
        do {
            try await controller?.renameLUT(item.id, to: name)
            answer(CameraNotice(tone: .good, title: String(localized: "LUT rinominato"), detail: nil))
            return nil
        } catch {
            return error.explanation(for: name)
        }
    }

    func duplicate(lut item: LUTItem) async {
        do {
            let copy = try await controller?.duplicateLUT(item.id)
            answer(CameraNotice(tone: .good, title: String(localized: "Creato «\(copy?.name ?? "")»"), detail: nil))
        } catch {
            answer(CameraNotice(tone: .bad, title: String(localized: "Non duplicato"), detail: error.explanation(for: item.name)))
        }
    }

    func delete(lut item: LUTItem) async {
        do {
            guard let gone = try await controller?.deleteLUT(item.id) else { return }
            answer(
                CameraNotice(
                    tone: .good, title: String(localized: "LUT «\(gone.name)» eliminato"),
                    detail: gone.wasInUse ? String(localized: "Era in uso: la camera passa a «Nessuno».") : nil))
        } catch {
            answer(CameraNotice(tone: .bad, title: String(localized: "Non eliminato"), detail: error.explanation(for: item.name)))
        }
    }

    /// A file to share. It stays until the next one: AirDrop may still read it
    /// when the sheet is already closed.
    func export(lut item: LUTItem) async -> URL? {
        do {
            guard let file = try await controller?.exportLUT(item.id) else { return nil }
            if let lastExport { try? FileManager.default.removeItem(at: lastExport.deletingLastPathComponent()) }
            lastExport = file
            return file
        } catch {
            answer(CameraNotice(tone: .bad, title: String(localized: "Non esportato"), detail: error.explanation(for: item.name)))
            return nil
        }
    }

    /// «È usato nel preset «Interviste», che resterà senza LUT.»
    func deleteText(lut item: LUTItem) -> String {
        let names = (controller?.presets(usingLUT: item.id) ?? []).map { String(localized: "«\($0.name)»") }
        let kept = String(localized: "I video già registrati non cambiano.")
        switch names.count {
        case 0: return kept
        case 1: return String(localized: "È usato nel preset \(names[0]), che resterà senza LUT. \(kept)")
        default:
            let others = names.dropLast().joined(separator: ", ")
            return String(localized: "È usato nei preset \(others) e \(names[names.count - 1]), che resteranno senza LUT. \(kept)")
        }
    }
}
