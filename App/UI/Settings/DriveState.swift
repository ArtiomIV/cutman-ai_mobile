import CutmanAppModel
import CutmanCamera

/// What a drive that is there is good for.
struct DriveState: Equatable {
    var detail = ""
    var warning: String?
    var isUsable = true

    /// - Parameters:
    ///   - notWritable: it refuses every file, and this is what iOS says of it.
    ///   - tooSlow: for the format in use, as measured.
    init(_ drive: ExternalDrive, isBusy: Bool, notWritable: DriveVolume? = nil, isTested: Bool, tooSlow: String?) {
        detail = drive.freeBytes.map { String(localized: "\(ScreenFormat.bytes($0)) liberi") } ?? String(localized: "Spazio libero non noto")
        if isTested { detail += " · " + String(localized: "provo la velocità…") }
        if let notWritable {
            isUsable = false
            if let format = notWritable.format { detail += " · \(format)" }
            warning =
                String(localized: "Non scrivibile. Serve un supporto in formato exFAT. Formattarlo cancella tutto quello che contiene.")
            return
        }
        switch drive.fitness {
        case .full:
            isUsable = false
            warning = String(localized: "Pieno. Svuotalo o scegline un altro.")
        case _ where isBusy: warning = String(localized: "Non risponde. Staccalo e ricollegalo.")
        case _ where tooSlow != nil: warning = tooSlow
        case .slow: warning = String(localized: "Lento per registrare: puoi usarlo, ma il suo file può fermarsi.")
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
