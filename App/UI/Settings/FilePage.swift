import CutmanAppModel
import CutmanCamera
import SwiftUI

/// Q16, S4: where the operator's file goes, and what there will be at the
/// stop. The place is not in the presets: it depends on what is connected.
struct FilePage: View {
    let host: CameraHost
    let controller: CameraController
    @State private var toFree = MoviesToFree()

    private var storage: TakeStorage { controller.storage }

    var body: some View {
        VStack(spacing: 8) {
            choice(
                .gallery, String(localized: "Galleria di questo iPhone"),
                detail: host.freeBytes.map { String(localized: "\(ScreenFormat.bytes($0)) liberi") } ?? "", icon: .gallery,
                identifier: "gallery")
            externalStorage
            let isRefused = host.refusal(of: .noCopy) != nil
            choice(
                .noCopy, String(localized: "Non tenere una copia"),
                detail: isRefused ? "" : String(localized: "I video vanno solo alla regia."), icon: .monitor, identifier: "none")
        }
        if controller.nextPlan.hasProResOnPhone, let left = controller.minutesLeft {
            SettingsNote(text: proResNote(left))
        }
        if host.isRecording { SettingsNote(text: String(localized: "Vale dalla prossima ripresa.")) }
        NextFiles(files: TakeFile.next(host, controller))
        if storage.isSupported { driveVideos }
        if let explained {
            muted(explained).accessibilityIdentifier("file.explained")
        }
        missingCopies.freesMovies(host, $toFree)
        if isDriveChosen {
            muted(String(localized: "Sul supporto i video stanno nella cartella DCIM. L'app non li elimina mai da sola: puoi farlo solo tu, da «Video sul supporto»."))
        }
        muted(String(localized: "Cosa si registra (codec, colore, qualità) si sceglie in «Formato»."))
    }

    private func muted(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
    }

    private func proResNote(_ left: Int) -> String {
        let weight = CameraWords.weight(controller.rates[controller.book.current.fileFormat])
        let note = String(localized: "ProRes sul telefono: \(weight), ancora \(CameraWords.minutes(left)).")
        guard storage.isSupported else { return note }
        return note + " "
            + String(localized: "Sopra \(SaveRules.proResLimit(controller.conditions)) serve un supporto esterno.")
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

    // MARK: - External storage

    private static let external = String(localized: "Supporto esterno")

    private var isDriveChosen: Bool { storage.target.driveID != nil }

    @ViewBuilder
    private var externalStorage: some View {
        if !storage.isSupported {
            // Off, with the reason of `SaveRules`.
            choice(.drive(id: "", name: ""), Self.external, detail: "", icon: .usb, identifier: "unsupported")
        } else if storage.access != .granted {
            permission
        } else if storage.drives.isEmpty, !isDriveChosen {
            Card {
                HStack(spacing: 14) {
                    PlainIcon(.usb).frame(width: 24, height: 24).foregroundStyle(Palette.muted)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.external).font(.callout.weight(.semibold)).foregroundStyle(Palette.text)
                        muted(String(localized: "Collegalo alla porta USB-C del telefono: compare qui da solo."))
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("place.noDrive")
            }
        } else {
            if storage.drive == nil, isDriveChosen {
                choice(
                    storage.target, Self.external, detail: storage.target.name,
                    warning: String(localized: "Non collegato. Collegalo alla porta USB-C del telefono."), icon: .usb,
                    identifier: "drive.missing")
            }
            ForEach(storage.drives) { drive in
                let state = DriveState(drive, of: host)
                choice(
                    .drive(id: drive.id, name: drive.name), Self.external, detail: "\(drive.name) · \(state.detail)",
                    warning: state.warning, isOff: !state.isUsable, icon: .usb, identifier: "drive.\(drive.id)")
            }
        }
    }

    /// iOS asks once: after a no only its Settings change it.
    private var permission: some View {
        Card {
            HStack(spacing: 10) {
                PlainIcon(.usb).frame(width: 24, height: 24).foregroundStyle(Palette.yellow)
                Text(Self.external).font(.callout.weight(.semibold)).foregroundStyle(Palette.text)
            }
            muted(String(localized: "Serve il tuo permesso, per leggerne il nome e scriverci i video."))
            if storage.access == .denied {
                IOSSettingsButton(isRecording: host.isRecording)
            } else {
                Button("Consenti il supporto esterno") { Task { await storage.allowDrives() } }
                    .buttonStyle(.primary)
                    // The question of iOS would cover a recording.
                    .disabled(host.isRecording)
                    .accessibilityIdentifier("place.allow")
            }
        }
    }

    /// S4: to what the app has recorded there, also with no drive.
    private var driveVideos: some View {
        RowsCard {
            Button { host.settingsPage = .driveVideos } label: {
                InfoRow(title: SettingsPage.driveVideos.title, value: SettingsPage.driveVideos.value(host), leadsOn: true) {
                    PlainIcon(.gallery)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("file.driveVideos")
        }
        // While it records the drive is the camera's: counted after the stop.
        .task(id: host.isRecording ? [] : storage.drives.map(\.id)) { await host.driveVideos?.shelf.count() }
    }

    // MARK: - A choice

    private func choice(
        _ target: SaveTarget, _ title: String, detail: String, warning: String? = nil, isOff: Bool = false,
        icon: PlainIcon.Name, identifier: String
    ) -> some View {
        let refusal = host.refusal(of: target)
        let isOn = target == .gallery ? controller.copiesToGallery && !isDriveChosen : target == storage.target
        return ChoiceCard(
            title: title, detail: detail, warning: refusal ?? warning,
            isOn: isOn && !(target == .noCopy && refusal != nil), isOff: refusal != nil || isOff
        ) {
            host.save(to: target)
            if target == .noCopy, !host.waitingForCopy.isEmpty { toFree.ask(host) }
        } leading: {
            PlainIcon(icon).frame(width: 24, height: 24).foregroundStyle(Palette.text)
        }
        .accessibilityIdentifier("place.\(identifier)")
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

/// «Allo stop» (P1, S4): the files of the next recording, as things are now.
private struct NextFiles: View {
    let files: [TakeFile]

    var body: some View {
        Card {
            Text("Allo stop").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text)
            ForEach(files, id: \.self) { file in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(file.name).font(.subheadline).foregroundStyle(Palette.text)
                        Text(file.place).font(.footnote).foregroundStyle(Palette.muted)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(file.weight).condensed(.subheadline, .medium).monospacedDigit().foregroundStyle(Palette.yellow).fixedSize()
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("file.next")
    }
}
