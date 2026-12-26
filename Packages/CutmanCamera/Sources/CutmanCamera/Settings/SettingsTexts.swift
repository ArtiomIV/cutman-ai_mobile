import Foundation

/// The settings in words, as the presets show them. Pure: `lutName` gives the
/// name of a LUT by id (`CameraController.lutName`).
extension CameraSettings {
    /// «4K/30 · ISO 640 · Contrasto»: the line under a preset's name.
    public func summary(lutName: (String?) -> String) -> String {
        "\(resolution.text)/\(wantedFPS) · ISO \(Self.text(iso: iso)) · \(lutID == nil ? String(localized: "Nessun LUT") : lutName(lutID))"
    }

    /// «4K · 30 fps · ISO 1600 · tempo 1/100 · 50 Hz · LUT Contrasto»: what «Nuovo
    /// preset» is about to save. After the ISO only what is not automatic, and
    /// the antiflicker.
    public func longSummary(lutName: (String?) -> String) -> String {
        var parts = ["\(resolution.text)", "\(wantedFPS) fps"]
        if shape != .auto { parts.append(shape.text) }
        parts.append("ISO \(Self.text(iso: iso))")
        if case .fixed(let seconds) = shutter { parts.append(String(localized: "tempo \(Self.text(shutter: seconds))")) }
        if let hertz = antiflicker.text { parts.append(hertz) }
        if focus != .auto { parts.append(String(localized: "fuoco \(Self.text(focus: focus))")) }
        if whiteBalance != .auto { parts.append(Self.text(white: whiteBalance)) }
        if let lutID {
            let name = lutName(lutID)
            parts.append(name == LUTLibrary.deletedName ? name : "LUT \(name)")
        } else {
            parts.append(String(localized: "Nessun LUT"))
        }
        if saveFormat != .standard { parts.append(fileFormat.fullName) }
        return parts.joined(separator: " · ")
    }

    /// What is different now from a preset, in the order of the panel.
    public func differences(from preset: CameraSettings, lutName: (String?) -> String) -> [SettingDifference] {
        var found: [SettingDifference] = []
        func compare(_ setting: SettingDifference.Setting, _ text: (CameraSettings) -> String, _ same: Bool) {
            guard !same else { return }
            found.append(SettingDifference(setting: setting, preset: text(preset), now: text(self)))
        }
        func onOff(_ on: Bool) -> String { on ? String(localized: "acceso") : String(localized: "spento") }
        compare(.resolution, { $0.resolution.text }, resolution == preset.resolution)
        compare(.frameRate, { "\($0.wantedFPS)" }, wantedFPS == preset.wantedFPS)
        compare(.shape, { $0.shape.text }, shape == preset.shape)
        compare(.stabilization, { $0.stabilization.text }, stabilization == preset.stabilization)
        compare(.iso, { Self.text(iso: $0.iso) }, iso == preset.iso)
        compare(.shutter, { Self.text(shutter: $0.shutter) }, shutter == preset.shutter)
        compare(.antiflicker, { $0.antiflicker.text ?? onOff(false) }, antiflicker == preset.antiflicker)
        compare(.focus, { Self.text(focus: $0.focus) }, focus == preset.focus)
        compare(.whiteBalance, { Self.text(white: $0.whiteBalance) }, whiteBalance == preset.whiteBalance)
        compare(.lut, { lutName($0.lutID) }, lutID == preset.lutID)
        compare(
            .lutIntensity, { ScreenLanguage.percent(Self.whole(Double($0.lutIntensity) * 100)) }, lutIntensity == preset.lutIntensity)
        compare(.lutInVideo, { onOff($0.lutInVideo) }, lutInVideo == preset.lutInVideo)
        compare(.saveFormat, { $0.saveFormat.name }, saveFormat == preset.saveFormat)
        compare(.custom, { $0.custom.file.fullName }, custom == preset.custom || !usesCustom(or: preset))
        return found
    }

    /// The values of «Personalizzato» count only where it is in use.
    func isSame(as other: CameraSettings) -> Bool {
        var other = other
        if !usesCustom(or: other) { other.custom = custom }
        return self == other
    }

    private func usesCustom(or other: CameraSettings) -> Bool { saveFormat == .custom || other.saveFormat == .custom }

    // MARK: - Values

    /// «1600», «Auto».
    public static func text(iso: ManualValue<Float>) -> String {
        iso.value.map { whole(Double($0)) } ?? auto
    }

    /// «1/100», «Auto».
    public static func text(shutter: ManualValue<Double>) -> String {
        shutter.value.map { text(shutter: $0) } ?? auto
    }

    /// «45 %», from near to far; «Auto».
    public static func text(focus: ManualValue<Float>) -> String {
        focus.value.map(text(lens:)) ?? auto
    }

    /// «5600 K», «5600 K, tinta +10»; «Auto».
    public static func text(white: ManualValue<WhiteBalance>) -> String {
        white.value.map { text(white: $0) } ?? auto
    }

    public static func text(shutter seconds: Double) -> String {
        guard seconds > 0 else { return "–" }
        return seconds < 0.4 ? "1/\(whole(1 / seconds))" : "\(whole(seconds.rounded(.up))) s"
    }

    public static func text(lens position: Float) -> String { ScreenLanguage.percent(whole(Double(position) * 100)) }

    public static func text(white: WhiteBalance) -> String {
        let tint = Int(white.tint.clamped(to: -999...999).rounded())
        let kelvin = "\(whole(white.kelvin)) K"
        return tint == 0 ? kelvin : String(localized: "\(kelvin), tinta \(signed(tint))")
    }

    /// `Int` would close the app for what is not a number, or is too large.
    private static func whole(_ value: Double) -> String {
        abs(value) < 1e9 ? "\(Int(value.rounded()))" : "–"
    }

    /// «+18», «0», «-8».
    public static func signed(_ value: Int) -> String { value > 0 ? "+\(value)" : "\(value)" }

    static let auto = "Auto"
}

extension VideoResolution {
    public var text: String { self == .uhd4K ? "4K" : "1080p" }
}

extension StabilizationMode {
    public var text: String {
        switch self {
        case .off: String(localized: "Spenta")
        case .standard: "Standard"
        case .cinematic: String(localized: "Cinematica")
        case .cinematicExtended: String(localized: "Cinematica estesa")
        }
    }
}

/// One value that is not the preset's.
public struct SettingDifference: Sendable, Equatable, Identifiable {
    public enum Setting: String, Sendable, CaseIterable {
        case resolution, frameRate, shape, stabilization, iso, shutter, antiflicker, focus, whiteBalance, lut, lutIntensity
        case lutInVideo, saveFormat, custom

        public var name: String {
            switch self {
            case .resolution: String(localized: "Risoluzione")
            case .frameRate: "FPS"
            case .shape: String(localized: "Proporzioni")
            case .stabilization: String(localized: "Stabilizzazione")
            case .iso: "ISO"
            case .shutter: String(localized: "Tempo")
            case .antiflicker: String(localized: "Antisfarfallio")
            case .focus: String(localized: "Fuoco")
            case .whiteBalance: "Kelvin"
            case .lut: "LUT"
            case .lutIntensity: String(localized: "Intensità del LUT")
            case .lutInVideo: String(localized: "LUT nel video")
            case .saveFormat: String(localized: "Qualità")
            case .custom: SaveFormat.custom.name
            }
        }
    }

    public var setting: Setting
    public var preset: String
    public var now: String
    public var id: Setting { setting }

    /// «ISO: 640 nel preset, 1600 adesso».
    public var text: String { String(localized: "\(setting.name): \(preset) nel preset, \(now) adesso") }
}

/// Why a change of the settings, or a preset, was not applied.
public enum ChangeRefusal: Sendable, Equatable {
    /// They change the file being written: all of «Formato», and the
    /// stabilization.
    case whileRecording([SettingDifference.Setting])
    case cameraFailed
    /// A lens that cannot go on with the colours being recorded.
    case lensWithout(VideoColour, fps: Int)

    public var text: String {
        switch self {
        case .whileRecording(let settings):
            settings.isEmpty
                ? String(localized: "Mentre registri non si cambiano formato e stabilizzazione. Ferma la ripresa e riprova.")
                : String(
                    localized:
                        "Mentre registri non si cambiano formato e stabilizzazione. Ferma la ripresa e riprova (\(settings.map(\.name).joined(separator: ", ")))."
                )
        case .lensWithout(let colour, let fps):
            colour == .hdr
                ? String(localized: "Questo obiettivo non ha l'HDR a \(String(fps)) fps. Ferma la ripresa e riprova.")
                : String(localized: "Questo obiettivo non ha il Log a \(String(fps)) fps. Ferma la ripresa e riprova.")
        case .cameraFailed: String(localized: "La camera non ha accettato i valori: restano quelli di prima.")
        }
    }
}
