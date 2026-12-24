import CutmanAppModel
import CutmanCamera
import SwiftUI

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
    var body: some View {
        CameraPage {
            title("CutManAI non può usare la fotocamera")
            detail(
                "Apri le Impostazioni di iOS e accendi «Fotocamera» per CutManAI. Quando torni qui la camera riparte da sola.")
            IOSSettingsButton(kind: .primary)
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
