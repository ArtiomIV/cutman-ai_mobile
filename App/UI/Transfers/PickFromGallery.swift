import CutmanAppModel
import PhotosUI
import SwiftUI

/// «Scegli dalla galleria», with what the library answered.
struct PickFromGallery: View {
    let model: AppModel
    @State private var isPickerShown = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var isPreparing = false

    var body: some View {
        if let notice = model.libraryNotice, notice != .needsFullAccess {
            LibraryNoticeCard(notice: notice, isRecording: model.isCameraRecording)
        }
        Button {
            Task {
                isPreparing = true
                if await model.prepareToPick() { isPickerShown = true }
                isPreparing = false
            }
        } label: {
            HStack(spacing: 8) {
                if isPreparing { ProgressView().tint(Palette.text) }
                Text("Scegli dalla galleria")
            }
        }
        .buttonStyle(.ghost)
        .disabled(isPreparing)
        .accessibilityIdentifier("transfers.pick")
        .photosPicker(
            isPresented: $isPickerShown, selection: $picked, maxSelectionCount: nil, selectionBehavior: .ordered,
            matching: .videos, preferredItemEncoding: .current, photoLibrary: .shared()
        )
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            let identifiers = items.compactMap(\.itemIdentifier)
            picked = []
            Task { await model.addPicked(identifiers) }
        }
    }
}
