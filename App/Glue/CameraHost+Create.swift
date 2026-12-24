import CutmanCamera
import Foundation
import Observation

/// «Crea il tuo LUT» (O5, O13): moved, not saved yet.
@MainActor
@Observable
final class LUTDraft {
    fileprivate(set) var recipe = LUTRecipe()
    /// The LUT it starts from; `nil` = the colours of the phone.
    fileprivate(set) var baseID: String?
    var name: String
    /// Why it was not saved.
    fileprivate(set) var problem: String?
    fileprivate(set) var isSaving = false

    fileprivate init(name: String) { self.name = name }
}

/// Making a LUT over the live picture (T16.25).
extension CameraHost {
    /// From the panel, or from «Impostazioni › LUT»: always on the camera.
    func createLUT() {
        guard !explainBlock(), let controller else { return }
        goToCamera(with: .creating(LUTDraft(name: controller.proposedNameForCreatedLUT)))
        showCard()
    }

    /// A slider moved: the right half follows.
    func adjust(_ draft: LUTDraft, _ slider: LUTRecipe.Slider, to value: Int) {
        guard !draft.isSaving, draft.recipe[slider] != value else { return }
        draft.recipe[slider] = value
        showCard()
    }

    /// «Parti da».
    func start(_ draft: LUTDraft, from lutID: String?) {
        guard !draft.isSaving else { return }
        draft.baseID = lutID
        showCard()
    }

    /// «Azzera»: the sliders; name and start stay.
    func reset(_ draft: LUTDraft) {
        guard !draft.isSaving else { return }
        draft.recipe = LUTRecipe()
        showCard()
    }

    /// «Salva e usa».
    func saveCreated() async {
        guard case .creating(let draft) = card, !draft.isSaving, let controller else { return }
        draft.isSaving = true
        defer { draft.isSaving = false }
        do {
            let item = try await controller.save(draft.recipe, from: draft.baseID, named: draft.name)
            dismissCard()
            sayInUse(item)
        } catch {
            draft.problem = error.explanation(for: draft.name)
        }
    }
}
