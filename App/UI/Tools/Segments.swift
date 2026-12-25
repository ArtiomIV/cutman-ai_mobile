import CutmanCamera
import SwiftUI

/// Choices side by side, one chosen (Q11).
struct Segments<Value: Hashable>: View {
    struct Choice {
        var value: Value
        var title: String
        var spoken: String
        var isEnabled = true
    }

    let choices: [Choice]
    let selected: Value?
    let choose: (Value) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(choices, id: \.value) { choice in
                let isOn = choice.value == selected
                Button {
                    choose(choice.value)
                } label: {
                    Text(choice.title)
                        .condensed(.body)
                        .monospacedDigit()
                        .strikethrough(!choice.isEnabled)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(isOn ? Palette.background : choice.isEnabled ? Palette.text : Palette.dim)
                        .padding(.horizontal, 3)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(isOn ? Palette.yellow : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!choice.isEnabled)
                .accessibilityLabel(choice.spoken)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Palette.background, in: RoundedRectangle(cornerRadius: 12))
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

struct ResolutionSegments: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        Segments(
            choices: [VideoResolution.hd1080, .uhd4K].map { resolution in
                .init(
                    value: resolution, title: CameraWords.resolution(resolution),
                    spoken: String(localized: "Risoluzione \(CameraWords.resolution(resolution))"),
                    isEnabled: !controller.capabilities.frameRates(lens: controller.lensID, resolution: resolution).isEmpty)
            },
            selected: controller.book.current.resolution
        ) { resolution in
            Task { await host.change { $0.resolution = resolution } }
        }
    }
}

struct FrameRateSegments: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        let here = controller.frameRates
        // Those of the other lenses too, struck out: it is seen where they are.
        let all = CameraCapabilities.offeredFrameRates.filter { fps in
            controller.capabilities.lenses.contains { $0.supports(fps: fps, at: controller.book.current.resolution) }
        }
        let used = controller.capabilities.resolve(
            wanted: controller.book.current.wantedFPS, lens: controller.lensID,
            resolution: controller.book.current.resolution)?.fps
        Segments(
            choices: all.map {
                .init(value: $0, title: "\($0)", spoken: String(localized: "\(String($0)) fotogrammi al secondo"), isEnabled: here.contains($0))
            },
            selected: used
        ) { fps in
            Task { await host.change { $0.wantedFPS = fps } }
        }
    }
}
