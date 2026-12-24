import CutmanCamera
import SwiftUI

/// What helps the eye and is never in the video (O20): switched on one by one.
struct AidsPanel: View {
    let host: CameraHost
    let controller: CameraController
    let isLandscape: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if !isLandscape { title }
                if isLandscape {
                    chips
                    line
                }
                CloseButton(identifier: "camera.aids.close") { host.panel = nil }
            }
            if !isLandscape {
                HStack(spacing: 8) { chips }
                line
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Palette.background.opacity(0.88), in: Rectangle())
    }

    private var title: some View {
        Text("Aiuti")
            .font(.subheadline.weight(.bold))
            .foregroundStyle(Palette.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var chips: some View {
        let off = controller.areAidsOffForRate
        chip("Fuoco", \.peaking, isOff: off, help: "Un contorno verde su quello che è nitido", id: "camera.aids.focus")
        chip("Zebra", \.zebra, isOff: off, help: "Righe sulle zone troppo chiare", id: "camera.aids.zebra")
        chip("Audio", \.audio, isOff: false, help: "I livelli del microfono", id: "camera.aids.audio")
    }

    private func chip(
        _ title: String, _ aid: WritableKeyPath<CameraAids, Bool>, isOff: Bool, help: String, id: String
    ) -> some View {
        let isOn = controller.aids[keyPath: aid]
        return Button {
            controller.setAids { $0[keyPath: aid].toggle() }
        } label: {
            Text(title).frame(maxWidth: isLandscape ? nil : .infinity)
        }
        // Above 60 fps it is kept for later, and the line says so.
        .buttonStyle(PanelPillStyle(isOn: isOn, isDimmed: isOff))
        .fixedSize(horizontal: isLandscape, vertical: false)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "Acceso" : "Spento")
        .accessibilityHint(isOff ? controller.aidsOffText ?? help : help)
        .accessibilityIdentifier(id)
    }

    private var line: some View {
        let off = controller.aidsOffText
        return Text(
            off ?? "Fuoco: contorno verde su ciò che è nitido. Zebra: righe dove è troppo chiaro. Mai nel video."
        )
        .font(.footnote)
        .foregroundStyle(off == nil ? Palette.text : Palette.yellow)
        .lineLimit(isLandscape ? 3 : 2)
        .minimumScaleFactor(0.75)
        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44, alignment: .leading)
        .accessibilityIdentifier("camera.aids.line")
    }
}

/// The levels of the microphone: standing on a phone lying down, lying on one
/// held upright. Too loud is red, and written.
struct AudioBars: View {
    let host: CameraHost
    let controller: CameraController
    let isVertical: Bool

    private static let segments = 12

    var body: some View {
        let levels = controller.live.audio
        let isLoud = levels.contains(where: \.isClipping)
        let channels = levels.isEmpty ? [AudioLevel(decibels: AudioLevel.floor, isClipping: false)] : levels
        Group {
            if isVertical {
                VStack(spacing: 4) {
                    HStack(spacing: 3) {
                        ForEach(channels.indices, id: \.self) { bar(channels[$0]) }
                    }
                    .frame(width: 26, height: 150)
                    // Its place is always there.
                    words(isLoud).frame(width: 48, height: 40, alignment: .top)
                }
                .padding(.top, 8)
                .frame(width: 52)
            } else {
                VStack(spacing: 3) {
                    ForEach(channels.indices, id: \.self) { bar(channels[$0]).frame(height: channels.count > 1 ? 5 : 8) }
                }
                .frame(maxWidth: .infinity, minHeight: 28)
                .padding(.horizontal, 8)
                .overlay(alignment: .trailing) { words(isLoud).padding(.trailing, 4) }
            }
        }
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
        .dynamicTypeSize(...DynamicTypeSize.large)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Livello dell'audio")
        .accessibilityValue(value(levels, isLoud))
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("camera.audio")
    }

    private func bar(_ level: AudioLevel) -> some View {
        let lit = Int((level.fraction * Double(Self.segments)).rounded())
        let layout = isVertical ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 3))
        return layout {
            ForEach(0..<Self.segments, id: \.self) { index in
                // Upwards, and from left to right.
                let isLit = (isVertical ? Self.segments - 1 - index : index) < lit
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isLit ? level.isClipping ? Palette.red : Palette.green : Palette.strongBorder.opacity(0.8))
            }
        }
    }

    @ViewBuilder
    private func words(_ isLoud: Bool) -> some View {
        if isLoud {
            note("Troppo forte", Palette.red, icon: "exclamationmark.triangle.fill")
        } else if !host.hasMicrophone {
            note("Senza microfono", Palette.card, icon: nil)
        }
    }

    private func note(_ text: String, _ color: Color, icon: String?) -> some View {
        HStack(spacing: 3) {
            if let icon, !isVertical { Image(systemName: icon) }
            Text(text).multilineTextAlignment(.center)
        }
        .font(.caption2.weight(.bold))
        .foregroundStyle(Color.white)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(color, in: RoundedRectangle(cornerRadius: 4))
    }

    private func value(_ levels: [AudioLevel], _ isLoud: Bool) -> String {
        if !host.hasMicrophone { return "Senza microfono" }
        if isLoud { return "Troppo forte" }
        guard let loudest = levels.map(\.decibels).max() else { return "Nessun suono" }
        return "\(Int(loudest.rounded())) decibel"
    }
}
