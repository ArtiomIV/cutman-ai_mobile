import CutmanAppModel
import CutmanCamera
import SwiftUI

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
            title(String(localized: "Per registrare servono tre permessi"))
            // not translated: the name of the symbol
            row("camera", String(localized: "Fotocamera"), String(localized: "Per riprendere."))
            // not translated: the name of the symbol
            row("mic", String(localized: "Microfono"), String(localized: "La regia trova i momenti forti anche dal boato del pubblico."))
            row("photo.on.rectangle", String(localized: "Foto"), String(localized: "Per la copia di sicurezza in galleria."))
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
            title(String(localized: "CutManAI non può usare la fotocamera"))
            detail(
                String(localized: "Apri le Impostazioni di iOS e accendi «Fotocamera» per CutManAI. Quando torni qui la camera riparte da sola."))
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
                title(String(localized: "Non c'è posto per i video"))
                detail(String(localized: "Libera spazio sul telefono, poi chiudi e riapri l'app."))
            }
        } else if host.controller?.state == .unavailable(.noCamera) {
            CameraPage { title(String(localized: "La fotocamera non è disponibile su questo dispositivo")) }
        } else if host.failure == .noEngine || host.controller?.isUnavailable == true {
            CameraPage {
                title(String(localized: "La fotocamera non si è accesa"))
                detail(
                    host.cameraFailure?.isInUseElsewhere == true
                        ? String(localized: "La sta usando un'altra app: chiudila. L'app riprova da sola.")
                        : String(localized: "L'app continua a riprovare da sola. Se non basta, riavvia il telefono."))
                Button("Riprova") { host.reopen() }.buttonStyle(.primary)
                if let code = host.cameraFailure?.code {
                    Text("Codice: \(code)")
                        .font(.caption)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("camera.failure")
                }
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
