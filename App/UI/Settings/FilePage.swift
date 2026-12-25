import CutmanCamera
import SwiftUI

/// Q16: what becomes of a recording. One row for each choice, then the files
/// there will be.
struct FilePage: View {
    let host: CameraHost
    let controller: CameraController
    @State private var toFree = MoviesToFree()

    var body: some View {
        RowsCard {
            row(.saveFormat, .film)
            RowLine()
            row(.savePlace, controller.storage.target.driveID == nil ? .gallery : .usb)
        }
        NextFiles(files: TakeFile.next(host, controller))
        if let explained {
            Text(explained)
                .font(.footnote)
                .foregroundStyle(Palette.muted)
                .accessibilityIdentifier("file.explained")
        }
        missingCopies.freesMovies(host, $toFree)
    }

    /// Why the regia does not get the next one by itself.
    private var explained: String? {
        switch controller.conditions.regia {
        case .byItself: nil
        case .byHand: String(localized: "L'invio automatico è spento.")
        case .notInUse: host.model.usesRegia
            ? String(localized: "La regia non è collegata.") : String(localized: "La regia non è in uso.")
        }
    }

    private func row(_ page: SettingsPage, _ icon: PlainIcon.Name) -> some View {
        Button {
            host.settingsPage = page
        } label: {
            InfoRow(title: page.title, value: page.value(host), leadsOn: true) { PlainIcon(icon) }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(page.title)
        .accessibilityValue(page.value(host))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("file.\(page.rawValue)")
    }

    /// The videos that wait for their copy, and why.
    @ViewBuilder
    private var missingCopies: some View {
        let isBlocked = host.access != .explain && !host.hasPhotos
        VStack(alignment: .leading, spacing: 10) {
            if host.onlyInApp > 0 { SettingsNote(text: CameraWords.onlyInApp(host.onlyInApp)) }
            if controller.copiesToGallery, isBlocked {
                SettingsNote(
                    text: !host.model.sendsCameraVideos
                        ? String(localized: "Senza il permesso Foto i video restano solo nell'app. Quando lo dai, li copio in galleria.")
                        : String(localized: "Senza il permesso Foto le copie non si fanno e i video restano sul telefono, anche dopo l'invio."))
                IOSSettingsButton(isRecording: host.isRecording)
            }
            if !host.waitingForCopy.isEmpty, isBlocked || !controller.copiesToGallery {
                Button(CameraWords.freeButton(host.waitingForCopy.count)) { toFree.ask(host) }
                    .buttonStyle(.small)
                    .accessibilityIdentifier("camera.free")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// «Allo stop» (P1): the files of the next recording, as things are now.
private struct NextFiles: View {
    let files: [TakeFile]

    var body: some View {
        Card {
            Text("Allo stop").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text)
            ForEach(files, id: \.self) { file in
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.name).font(.subheadline).foregroundStyle(Palette.text)
                    Text(file.place).font(.footnote).foregroundStyle(Palette.muted)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("file.next")
    }
}
