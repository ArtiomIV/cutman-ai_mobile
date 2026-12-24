import CutmanAppModel
import CutmanCamera

/// What becomes of a recording: the regia, or only the gallery
/// («Invio automatico», «Usa la regia»).
extension CameraHost {
    /// How the regia is doing, for the words about the last recording: one
    /// that is not sent is a video of the phone alone.
    var connectionForLastTake: ConnectionStatus { model.isLastTakeSent ? model.connection : .off }

    /// Nobody else gets these: the copy is made whatever «Copia in galleria»
    /// said when they were begun. Written down first: tried again at the next
    /// launch if the app dies here.
    func wantCopies(of recordings: [StoredRecording]) {
        for item in recordings where item.gallery == .off { try? parts.store?.setGallery(item.id, .wanted) }
    }

    /// Whether the last recording is in the gallery too, or will be.
    var isLastTakeCopied: Bool {
        hasPhotos && (controller?.galleryCopy == true || !model.isLastTakeSent)
    }

    /// Finished, never sent by itself, and still in the app.
    var leftOutMovies: [StoredRecording] {
        guard let store = parts.store else { return [] }
        return store.all.filter {
            $0.state == .finished && model.isLeftOut(recordingID: $0.recordingID) && store.hasMovie($0.id)
        }
    }

    /// The copies of a recording were tried.
    func copyNotice(leftOut: Bool, failed: Bool) -> CameraNotice? {
        if failed { return CameraWords.copyFailed(isSent: !leftOut, hasPhotos: hasPhotos) }
        // With the regia not in use nobody expects it to be sent.
        return leftOut && model.usesRegia ? CameraWords.onlyInGallery : nil
    }
}

extension CameraWords {
    static let onlyInGallery = CameraNotice(
        tone: .warning, title: "Salvato in galleria", detail: "Non inviato: invio automatico spento.")

    /// Under «Copia in galleria», when it cannot be turned off.
    static func forcedCopy(usesRegia: Bool) -> String {
        usesRegia
            ? "Sempre accesa: l'invio automatico è spento, i video vanno in galleria."
            : "Sempre accesa: la regia non è in uso, i video vanno in galleria."
    }

    /// The word of the regia in the bar: the dot says how it is doing.
    @MainActor
    static func regiaShort(_ model: AppModel, isLandscape: Bool) -> String {
        if !model.sendsCameraVideos { return "Non invia" }
        return isLandscape ? regia(model.connection) : "Regia"
    }

    @MainActor
    static func regiaSpoken(_ model: AppModel) -> String {
        regia(model.connection) + (model.sendsCameraVideos ? "" : ", invio automatico spento")
    }

    /// Found again after a crash.
    static func recovered(_ name: String, isLeftOut: Bool, usesRegia: Bool) -> String {
        "Registrazione recuperata dopo un'interruzione: \(name)."
            + (isLeftOut && usesRegia ? " Non inviata: invio automatico spento." : "")
    }
}
