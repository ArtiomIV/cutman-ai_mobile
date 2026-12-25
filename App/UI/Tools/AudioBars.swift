import CutmanCamera
import SwiftUI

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
            note(String(localized: "Troppo forte"), Palette.red, icon: "exclamationmark.triangle.fill")
        } else if !host.hasMicrophone {
            note(String(localized: "Senza microfono"), Palette.card, icon: nil)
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
        if !host.hasMicrophone { return String(localized: "Senza microfono") }
        if isLoud { return String(localized: "Troppo forte") }
        guard let loudest = levels.map(\.decibels).max() else { return String(localized: "Nessun suono") }
        return String(localized: "\(String(Int(loudest.rounded()))) decibel")
    }
}
