import CutmanAppModel
import CutmanCamera
import SwiftUI

/// «Dove salvare» (P1, P2): the drives that are there, the phone, or nowhere
/// but the regia. Not in the presets.
struct SavePlacePage: View {
    let host: CameraHost
    let controller: CameraController
    @State private var toFree = MoviesToFree()

    private var storage: TakeStorage { controller.storage }

    var body: some View {
        title("SSD o disco esterno")
        if !storage.isSupported {
            SettingsNote(text: "Questo iPhone non registra su un disco esterno.")
        } else if storage.access != .granted {
            permission
        } else {
            drives
        }
        title("Senza SSD")
        VStack(spacing: 8) {
            choice(
                .gallery, "Galleria di questo iPhone", detail: host.freeBytes.map(Self.free) ?? "", icon: .gallery,
                identifier: "gallery")
            choice(
                .noCopy, "Non tenere una copia", detail: "I video vanno solo alla regia.", icon: .monitor,
                identifier: "none")
        }
        .freesMovies(host, $toFree)
        if storage.isSupported {
            Text("I video finiscono nella cartella DCIM dell'SSD. L'app non li cancella mai.")
                .font(.footnote)
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        if host.isRecording { SettingsNote(text: "Vale dalla prossima ripresa.") }
    }

    private static func free(_ bytes: Int64) -> String { "\(ItalianFormat.bytes(bytes)) liberi" }

    private func title(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.muted).accessibilityAddTraits(.isHeader)
    }

    // MARK: - Drives

    private var drives: some View {
        let isMissing = storage.drive == nil && isDriveChosen
        return VStack(spacing: 8) {
            if storage.drives.isEmpty, !isMissing {
                Card {
                    HStack(spacing: 14) {
                        PlainIcon(.usb).frame(width: 24, height: 24).foregroundStyle(Palette.muted)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Nessun SSD").font(.callout.weight(.semibold)).foregroundStyle(Palette.text)
                            Text("Collegalo alla porta USB-C del telefono: compare qui da solo.")
                                .font(.footnote)
                                .foregroundStyle(Palette.muted)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("place.noDrive")
                }
            }
            if isMissing {
                choice(
                    storage.target, storage.target.name, detail: "Collegalo alla porta USB-C del telefono.",
                    warning: "Non collegato", icon: .usb, identifier: "drive.missing")
            }
            ForEach(storage.drives) { drive in
                let state = DriveState(drive, of: host)
                choice(
                    .drive(id: drive.id, name: drive.name), drive.name, detail: state.detail, warning: state.warning,
                    isOff: !state.isUsable, icon: .usb, identifier: "drive.\(drive.id)")
            }
        }
    }

    private var isDriveChosen: Bool {
        if case .drive = storage.target { true } else { false }
    }

    /// iOS asks once: after a no only its Settings change it.
    private var permission: some View {
        Card {
            HStack(spacing: 10) {
                PlainIcon(.usb).frame(width: 24, height: 24).foregroundStyle(Palette.yellow)
                Text("Serve il tuo permesso").font(.callout.weight(.semibold)).foregroundStyle(Palette.text)
            }
            Text("Per leggere il nome di un disco esterno e scriverci i video.")
                .font(.footnote)
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if storage.access == .denied {
                IOSSettingsButton(isRecording: host.isRecording)
            } else {
                Button("Consenti il disco esterno") { Task { await storage.allowDrives() } }
                    .buttonStyle(.primary)
                    // The question of iOS would cover a recording.
                    .disabled(host.isRecording)
                    .accessibilityIdentifier("place.allow")
            }
        }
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
}

/// What a drive that is there is good for.
struct DriveState: Equatable {
    var detail = ""
    var warning: String?
    var isUsable = true

    /// - Parameters:
    ///   - notWritable: it refuses every file, and this is what iOS says of it.
    ///   - tooSlow: for the format in use, as measured.
    init(_ drive: ExternalDrive, isBusy: Bool, notWritable: DriveVolume? = nil, isTested: Bool, tooSlow: String?) {
        detail = drive.freeBytes.map { "\(ItalianFormat.bytes($0)) liberi" } ?? "Spazio libero non noto"
        if isTested { detail += " · provo la velocità…" }
        if let notWritable {
            isUsable = false
            if let format = notWritable.format { detail += " · \(format)" }
            warning =
                "Non scrivibile. Serve un disco in formato exFAT. Formattarlo cancella tutto quello che contiene."
            return
        }
        switch drive.fitness {
        case .full:
            isUsable = false
            warning = "Pieno. Svuotalo o scegline un altro."
        case _ where isBusy: warning = "Non risponde. Staccalo e ricollegalo."
        case _ where tooSlow != nil: warning = tooSlow
        case .slow: warning = "Lento per registrare: puoi usarlo, ma il suo file può fermarsi."
        case .good: break
        }
    }

    @MainActor
    init(_ drive: ExternalDrive, of host: CameraHost) {
        let storage = host.controller?.storage
        self.init(
            drive, isBusy: storage?.busy.contains(drive.id) == true, notWritable: storage?.notWritable[drive.id],
            isTested: storage?.testing == drive.id,
            tooSlow: drive.id == storage?.drive?.id ? host.driveTooSlow : nil)
    }
}
