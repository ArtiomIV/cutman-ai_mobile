import CutmanAppModel
import CutmanCamera
import SwiftUI
import UIKit

/// Lens, resolution and rate together (O21, O22): what one allows depends on
/// the others.
struct CameraFormatPanel: View {
    let host: CameraHost
    let controller: CameraController
    let isLandscape: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ForEach(controller.capabilities.lenses, content: lens)
                Button {
                    host.isFormatOpen = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 44, height: 44)
                        .background(Palette.background, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Chiudi")
                .accessibilityIdentifier("camera.format.close")
            }
            if isLandscape {
                HStack(spacing: 14) {
                    ResolutionSegments(host: host, controller: controller)
                    FrameRateSegments(host: host, controller: controller)
                    note
                }
            } else {
                FrameRateSegments(host: host, controller: controller)
                HStack(spacing: 12) {
                    ResolutionSegments(host: host, controller: controller)
                    note
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Palette.background.opacity(0.88), in: Rectangle())
    }

    private var note: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Palette.text)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .accessibilityIdentifier("camera.format.note")
    }

    private var text: String {
        if let lower = CameraWords.lowerRate(controller) { return lower }
        if (controller.active?.fps ?? 0) > 60 { return "A 120 le luci a 50 Hz possono sfarfallare." }
        return ""
    }

    private func lens(_ lens: LensCapability) -> some View {
        let isOn = lens.id == controller.lensID
        let top = controller.capabilities.frameRates(lens: lens.id, resolution: controller.book.current.resolution).last
        return Button {
            Task { await host.select(lens: lens.id) }
        } label: {
            VStack(spacing: 1) {
                Text(CameraWords.lens(lens.zoom)).font(.subheadline.weight(.bold))
                Text(top.map { "max \($0) fps" } ?? "non c'è")
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(isOn ? Palette.yellow : Palette.text)
            .frame(maxWidth: .infinity, minHeight: 48)
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(isOn ? Palette.yellow : Palette.strongBorder))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(top == nil)
        .opacity(top == nil ? 0.4 : 1)
        .accessibilityLabel("Obiettivo \(CameraWords.lens(lens.zoom)), \(top.map { "massimo \($0) fotogrammi" } ?? "non disponibile")")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Buttons side by side, one chosen (O6, O21).
struct Segments<Value: Hashable>: View {
    struct Choice {
        var value: Value
        var title: String
        var spoken: String
        var isEnabled = true
    }

    let choices: [Choice]
    let selected: Value?
    var width = Width.words
    let choose: (Value) -> Void

    enum Width {
        /// As wide as their words.
        case words
        /// As narrow as a finger allows.
        case narrow
        /// All the room there is, in equal parts.
        case equal
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(choices, id: \.value) { choice in
                let isOn = choice.value == selected
                Button {
                    choose(choice.value)
                } label: {
                    Text(choice.title)
                        .font(.subheadline.weight(.bold))
                        .strikethrough(!choice.isEnabled)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(isOn ? Palette.background : choice.isEnabled ? Palette.text : Palette.dim)
                        .padding(.horizontal, width == .words ? 9 : 3)
                        .frame(minWidth: 44, maxWidth: width == .words ? nil : width == .narrow ? 44 : .infinity, minHeight: 44)
                        .background(isOn ? Palette.yellow : Color.clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!choice.isEnabled)
                .accessibilityLabel(choice.spoken)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.strongBorder))
        .fixedSize(horizontal: width != .equal, vertical: true)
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
                    spoken: "Risoluzione \(CameraWords.resolution(resolution))",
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
                .init(value: $0, title: "\($0)", spoken: "\($0) fotogrammi al secondo", isEnabled: here.contains($0))
            },
            selected: used
        ) { fps in
            Task { await host.change { $0.wantedFPS = fps } }
        }
    }
}

/// O15d: what stopped the recording, what became of the video.
struct CameraCutCard: View {
    let host: CameraHost
    let cut: ClosedRecording
    let layout: CameraLayout

    var body: some View {
        ZStack(alignment: layout.isLandscape ? .center : .bottom) {
            Color.black.opacity(0.65)
                .accessibilityHidden(true)
            ScrollView {
                content
            }
            .scrollBounceBehavior(.basedOnSize)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: layout.isLandscape ? 480 : .infinity)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: layout.isLandscape ? 16 : 24))
            .overlay(
                RoundedRectangle(cornerRadius: layout.isLandscape ? 16 : 24).strokeBorder(Palette.border))
            .padding(.vertical, 16)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("camera.cut")
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(CameraWords.cutTitle(cut.cause))
                .font(.title3.weight(.semibold))
                .foregroundStyle(Palette.text)
                .accessibilityAddTraits(.isHeader)
            Text(CameraWords.cutText(cut, connection: host.connectionForLastTake, isHot: host.isTooHotToSend, copy: host.hasPhotos))
                .font(.subheadline)
                .foregroundStyle(Palette.muted)
            // Its line is always there: the buttons do not move when it goes.
            Text(host.resumeBlock ?? " ")
                .font(.footnote)
                .foregroundStyle(Palette.yellow)
                .accessibilityHidden(host.resumeBlock == nil)
            HStack(spacing: 10) {
                Button("Chiudi") { host.dismissCut() }
                    .buttonStyle(.ghost)
                Button("Riprendi") { Task { await host.record() } }
                    .buttonStyle(.primary)
                    .disabled(host.resumeBlock != nil)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Before the camera

/// A page in place of the picture: centred, scrolling when it does not fit.
private struct CameraPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) { content }
                    .frame(maxWidth: 480, alignment: .leading)
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaPadding(.vertical, 60)
        .background(Palette.background)
    }
}

/// O14a: what iOS is about to ask, and why.
struct CameraPermissionsPanel: View {
    let host: CameraHost

    var body: some View {
        CameraPage {
            title("Per registrare servono tre permessi")
            row("camera", "Fotocamera", "Per riprendere.")
            row("mic", "Microfono", "La regia trova i momenti forti anche dal boato del pubblico.")
            row("photo.on.rectangle", "Foto", "Per la copia di sicurezza in galleria.")
            Button {
                Task { await host.askPermissions() }
            } label: {
                if host.isAsking {
                    ProgressView().tint(Palette.background)
                } else {
                    Text("Continua")
                }
            }
            .buttonStyle(.primary)
            .disabled(host.isAsking)
        }
    }

    private func row(_ symbol: String, _ name: String, _ reason: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .foregroundStyle(Palette.yellow)
                .frame(width: 44, height: 44)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                Text(reason).font(.footnote).foregroundStyle(Palette.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// O14b. iOS restarts the app, or `CameraHost` asks again on the way back.
struct CameraRefusedPanel: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        CameraPage {
            title("CutManAI non può usare la fotocamera")
            detail(
                "Apri le Impostazioni di iOS e accendi «Fotocamera» per CutManAI. Quando torni qui la camera riparte da sola.")
            Button("Apri Impostazioni") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(.primary)
        }
    }
}

/// Starting, or it could not start.
struct CameraStartPanel: View {
    let host: CameraHost

    var body: some View {
        if host.failure == .noFolder {
            CameraPage {
                title("Non c'è posto per i video")
                detail("Libera spazio sul telefono, poi chiudi e riapri l'app.")
            }
        } else if host.controller?.state == .unavailable(.noCamera) {
            CameraPage { title("La fotocamera non è disponibile su questo dispositivo") }
        } else if host.failure == .noEngine || host.controller?.isUnavailable == true {
            CameraPage {
                title("La fotocamera non si è accesa")
                detail("Se un'altra app la sta usando, chiudila. Se succede ancora, riavvia il telefono.")
                Button("Riprova") { host.reopen() }.buttonStyle(.primary)
            }
        } else {
            CameraOpening()
        }
    }
}

@MainActor
private func title(_ text: String) -> some View {
    Text(text)
        .font(.title3.weight(.semibold))
        .foregroundStyle(Palette.text)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
}

@MainActor
private func detail(_ text: String) -> some View {
    Text(text)
        .font(.subheadline)
        .foregroundStyle(Palette.muted)
        .fixedSize(horizontal: false, vertical: true)
}
