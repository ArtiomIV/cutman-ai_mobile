import CutmanCamera
import SwiftUI

/// Q11, S2, S3: what is recorded. Where it goes is in «File».
struct FormatPage: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        Card {
            SectionTitle(String(localized: "Risoluzione"))
            ResolutionSegments(host: host, controller: controller)
            SectionTitle(String(localized: "Fotogrammi al secondo"))
            FrameRateSegments(host: host, controller: controller)
            if let why = CameraWords.missingRates(controller) { SettingsNote(text: why) }
            if controller.usedFPS > 60 {
                SettingsNote(text: String(localized: "A \(String(controller.usedFPS)) la stabilizzazione si spegne da sola."))
            }
            if host.isRecording { SettingsNote(text: String(localized: "Bloccato mentre registri.")) }
        }
        .disabled(host.isRecording)
        Card {
            SectionTitle(String(localized: "Proporzioni"))
            ShapeTiles(host: host, selected: controller.book.current.shape)
        }
        .disabled(host.isRecording)
        Card {
            SectionTitle(String(localized: "Qualità"))
            ForEach(SaveFormat.allCases, id: \.self, content: row)
            if controller.book.current.saveFormat == .custom { CustomFormatChoices(host: host, controller: controller) }
        }
        .disabled(host.isRecording)
        if controller.book.current.fileFormat != .standard, controller.conditions.regia != .notInUse {
            Text("Alla regia va sempre lo Standard: questo è il file in più che tieni tu.")
                .font(.footnote)
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("format.extra")
        }
    }

    private func row(_ quality: SaveFormat) -> some View {
        var settings = controller.book.current
        let isOn = settings.saveFormat == quality
        settings.saveFormat = quality
        let format = settings.fileFormat
        // «Personalizzato» is never off: what it cannot do is off inside it.
        let refusal = quality == .custom && !isOn ? nil : host.refusal(of: format)
        return ChoiceCard(
            title: quality.name, detail: quality.detail, warning: refusal,
            value: quality == .custom && !isOn ? nil : CameraWords.weight(controller.rates[format]), isInside: true,
            isOn: isOn, isOff: refusal != nil && quality != .custom
        ) {
            Task { await host.change { $0.saveFormat = quality } }
        } leading: {
        }
        .accessibilityIdentifier("quality.\(quality.rawValue)")
    }
}

/// S3: codec, colour and bitrate.
private struct CustomFormatChoices: View {
    let host: CameraHost
    let controller: CameraController

    private var custom: CustomFormat { controller.book.current.custom }

    var body: some View {
        SectionTitle(String(localized: "Codec"))
        Segments(
            choices: CodecFamily.allCases.map {
                .init(value: $0, title: $0.name, spoken: $0.name, isEnabled: refusal(of: $0) == nil)
            },
            selected: custom.codec
        ) { codec in
            change { $0.codec = codec }
        }
        ForEach(CodecFamily.allCases.compactMap(refusal), id: \.self) { SettingsNote(text: $0) }
        if custom.codec == .proRes {
            Segments(
                choices: ProResKind.allCases.map {
                    .init(value: $0, title: $0.name, spoken: String(localized: "Tipo di ProRes: \($0.name)"))
                },
                selected: custom.proRes
            ) { kind in
                change { $0.proRes = kind }
            }
        }
        SectionTitle(String(localized: "Colore"))
        Segments(
            choices: VideoColour.allCases.map {
                .init(
                    value: $0, title: $0.name, spoken: $0.name,
                    isEnabled: (custom.codec != .h264 || $0 == .rec709) && refusal(of: $0) == nil)
            },
            selected: custom.file.colour
        ) { colour in
            change { $0.colour = colour }
        }
        // The same for both.
        if custom.codec != .h264, let why = VideoColour.allCases.compactMap(refusal).first { SettingsNote(text: why) }
        if custom.codec != .proRes { bitrate }
        Text(note)
            .font(.footnote)
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("format.note")
    }

    @ViewBuilder
    private var bitrate: some View {
        let megabits = custom.file.megabits ?? custom.megabits
        HStack {
            SectionTitle(String(localized: "Bitrate"))
            Spacer(minLength: 8)
            Text(verbatim: "\(megabits) Mb/s").condensed(.callout).monospacedDigit().foregroundStyle(Palette.yellow)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("format.megabits")
        let names = [
            String(localized: "Bassa"), String(localized: "Media"), String(localized: "Alta"), String(localized: "Max"),
        ]
        Segments(
            choices: zip(CustomFormat.stops, names).map { .init(value: $0, title: $1, spoken: "\($1), \($0) Mb/s") },
            selected: megabits
        ) { stop in
            change { $0.megabits = stop }
        }
        let range = CustomFormat.megabits
        ValueSlider(
            name: String(localized: "Bitrate"), value: Double(megabits),
            range: Double(range.lowerBound)...Double(range.upperBound), step: 5, text: "\(megabits) Mb/s"
        ) { value in
            host.slide("bitrate") { $0.custom.megabits = Int((value / 5).rounded()) * 5 }
        }
        .accessibilityIdentifier("format.bitrate")
    }

    private var note: String {
        switch (custom.codec, custom.file.colour) {
        case (.h264, _): String(localized: "H.264 si apre ovunque, ma solo in Rec.709.")
        case (_, .log): String(localized: "Il LUT lo vedi sullo schermo, nel file no.")
        case (_, .hdr): String(localized: "HDR: più luce sugli schermi che lo mostrano. Il LUT non entra nel file.")
        case (.proRes, _): String(localized: "Il ProRes non ha un bitrate: decide il tipo.")
        default: String(localized: "HEVC pesa meno a parità di qualità.")
        }
    }

    private func refusal(of codec: CodecFamily) -> String? {
        // In colours every lens has: those have their own reason.
        codec == .proRes
            ? host.refusal(of: FileFormat(.proRes(custom.proRes), .rec709))
            : SaveRules.refusal(codec, controller.conditions)
    }

    private func refusal(of colour: VideoColour) -> String? { SaveRules.refusal(colour, controller.conditions) }

    private func change(_ edit: @escaping (inout CustomFormat) -> Void) {
        Task { await host.change { edit(&$0.custom) } }
    }
}

/// How long it still fits, and what is recorded: as the next take would be,
/// both its files counted.
struct FormatBar: View {
    let controller: CameraController

    var body: some View {
        let plan = controller.nextPlan
        let format = plan.second?.format ?? .standard
        let left = [controller.minutesLeft, controller.driveMinutesLeft].compactMap(\.self).min()
        let what =
            "\(CameraWords.size(controller.book.current, fps: controller.usedFPS)) · \(format.codec.name) · \(format.colour.name)"
        HStack(spacing: 10) {
            Text(left.map(CameraWords.minutes) ?? "–")
                .condensed(.title2, .bold)
                .monospacedDigit()
                .foregroundStyle(plan.hasProResOnPhone || controller.space != .enough ? Palette.yellow : Palette.text)
                .fixedSize()
            Spacer(minLength: 0)
            Text(what).condensed(.subheadline, .medium).foregroundStyle(Palette.muted).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 50)
        .background(Palette.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.border, lineWidth: 1))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([left.map(CameraWords.minutesSpoken), what].compactMap(\.self).joined(separator: ". "))
        .accessibilityIdentifier("settings.minutes")
    }
}

private struct SectionTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
    }
}

extension CameraController {
    /// Of this lens, with the wanted resolution and rate.
    var usedFPS: Int {
        let wanted = book.current
        return capabilities.resolve(wanted: wanted.wantedFPS, lens: lensID, resolution: wanted.resolution)?.fps
            ?? wanted.wantedFPS
    }
}
