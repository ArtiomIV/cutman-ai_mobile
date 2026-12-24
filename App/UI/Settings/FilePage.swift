import CutmanCamera
import SwiftUI

/// Q16: what becomes of a recording. One row for each choice.
struct FilePage: View {
    let host: CameraHost
    let controller: CameraController
    /// The movies the open question is about.
    @State private var toFree: [UUID] = []
    @State private var isAskingToFree = false

    var body: some View {
        RowsCard {
            SavePlaceRow(host: host, controller: controller, askToFree: askToFree)
        }
        SavePlaceNotes(host: host, controller: controller, askToFree: askToFree)
            .confirmationDialog(CameraWords.freeTitle(toFree.count), isPresented: $isAskingToFree, titleVisibility: .visible) {
                Button("Cancella dal telefono", role: .destructive) {
                    let ids = toFree
                    Task { await host.freeWaitingForCopy(ids) }
                }
                Button("Tienili sul telefono", role: .cancel) {}
            } message: {
                Text(CameraWords.freeText(toFree.count))
            }
    }

    private func askToFree() {
        toFree = host.waitingForCopy
        isAskingToFree = true
    }
}

/// «Dove salvare». When nothing goes to the regia the gallery is not a choice:
/// it is the only place of the videos.
private struct SavePlaceRow: View {
    let host: CameraHost
    let controller: CameraController
    let askToFree: () -> Void

    var body: some View {
        let isForced = !host.model.sendsCameraVideos
        let value = controller.copiesToGallery ? "Galleria" : "Solo regia"
        Menu {
            Picker("Dove salvare", selection: choice) {
                Text("Galleria").tag(true)
                Text("Solo regia").tag(false)
            }
        } label: {
            InfoRow(title: "Dove salvare", value: value, leadsOn: !isForced) { PlainIcon(.gallery) }
        }
        .buttonStyle(.plain)
        .disabled(isForced)
        .accessibilityLabel("Dove salvare")
        .accessibilityValue(value)
        .accessibilityIdentifier("file.place")
    }

    private var choice: Binding<Bool> {
        Binding(
            get: { controller.copiesToGallery },
            set: { on in
                host.setGalleryCopy(on)
                if !on, !host.waitingForCopy.isEmpty { askToFree() }
            })
    }
}

/// Why it is so, and the videos that wait for their copy.
private struct SavePlaceNotes: View {
    let host: CameraHost
    let controller: CameraController
    let askToFree: () -> Void

    var body: some View {
        let isForced = !host.model.sendsCameraVideos
        let isBlocked = host.access != .explain && !host.hasPhotos
        VStack(alignment: .leading, spacing: 10) {
            Text(
                isForced
                    ? CameraWords.forcedCopy(usesRegia: host.model.usesRegia)
                    : controller.copiesToGallery
                        ? "Ogni video va alla regia, con una copia in galleria."
                        : "I video vanno alla regia, senza copia in galleria."
            )
            .font(.footnote)
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("file.explained")
            if isForced, host.onlyInApp > 0 { SettingsNote(text: CameraWords.onlyInApp(host.onlyInApp)) }
            if controller.copiesToGallery, isBlocked {
                SettingsNote(
                    text: isForced
                        ? "Senza il permesso Foto i video restano solo nell'app. Quando lo dai, li copio in galleria."
                        : "Senza il permesso Foto le copie non si fanno e i video restano sul telefono, anche dopo l'invio.")
                IOSSettingsButton(isRecording: host.isRecording)
            }
            if !host.waitingForCopy.isEmpty, isBlocked || !controller.copiesToGallery {
                Button(CameraWords.freeButton(host.waitingForCopy.count), action: askToFree)
                    .buttonStyle(.small)
                    .accessibilityIdentifier("camera.free")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
