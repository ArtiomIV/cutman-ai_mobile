import CutmanAppModel
import CutmanProtocol
import SwiftUI

/// «Impostazioni» (N6, second phone).
struct SettingsScreen: View {
    @Bindable var model: AppModel
    let camera: CameraHost

    var body: some View {
        Screen(tab: .settings) {
            NavigationLink {
                CameraSettingsScreen(host: camera)
            } label: {
                Card {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Camera").font(.headline).foregroundStyle(Palette.text)
                            Text("Preset, risoluzione, FPS, ISO, LUT, copia in galleria")
                                .font(.footnote)
                                .foregroundStyle(Palette.muted)
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Palette.muted)
                            .accessibilityHidden(true)
                    }
                }
            }
            .accessibilityIdentifier("settings.camera")
            Card {
                SwitchRow(
                    title: "Modalità serata",
                    detail: "Schermo acceso e scurito, app aperta. Il modo più affidabile: tieni il telefono in carica.",
                    isOn: $model.isEveningMode)
            }
            Card {
                InfoLine(title: "Copie temporanee", value: ItalianFormat.bytes(model.stagingBytes))
                Text("Si cancellano da sole quando la regia conferma. I video in galleria non si toccano mai.")
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Card {
                InfoLine(title: "Rete", value: "Solo Wi-Fi")
                Text("Mai la rete cellulare.")
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
            }
            if model.record != nil || model.isUnpairing {
                Button {
                    model.isConfirmingUnpair = true
                } label: {
                    if model.isUnpairing {
                        HStack(spacing: 10) {
                            ProgressView().tint(Palette.red)
                            Text("Scollego il telefono…")
                        }
                    } else {
                        Text("Scollega questo telefono")
                    }
                }
                    .buttonStyle(.danger)
                    .disabled(model.isUnpairing)
                    // On the button: iOS 26 shows the dialog as a popover from it.
                    .confirmationDialog(
                        "Scollegare questo telefono?", isPresented: $model.isConfirmingUnpair,
                        titleVisibility: .visible
                    ) {
                        Button("Scollega", role: .destructive) {
                            Task { await model.unpair() }
                        }
                        Button("Annulla", role: .cancel) {}
                    } message: {
                        Text(unpairMessage)
                    }
                    .padding(.top, 8)
            } else {
                Text("Nessuna regia collegata.")
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
            }
            Text("CutManAI \(LiveComposition.appVersion) · protocollo \(ProtocolVersion.current)")
                .font(.caption)
                .foregroundStyle(Palette.dim)
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
        }
    }

    private var unpairMessage: String {
        let live = model.liveItemCount
        let videos =
            live == 0
            ? ""
            : (live == 1 ? "1 video non ancora consegnato viene tolto dalla lista. " : "\(live) video non ancora consegnati vengono tolti dalla lista. ")
        return videos
            + "Il telefono dimentica la regia e le sue chiavi, e lo dice alla regia, che libera la sua etichetta; per ricollegarlo serve un QR nuovo. I video in galleria restano."
    }
}

/// «Modalità serata» (N6, third phone): all black, the label big and dim,
/// how the sending goes. Any tap leaves.
struct EveningModeView: View {
    let model: AppModel

    var body: some View {
        // Landscape or a big text: it scrolls instead of being cut.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .contentShape(Rectangle())
        .onTapGesture { model.isEveningMode = false }
        .accessibilityIdentifier("screen.evening")
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }

    private var content: some View {
        let line = model.eveningLine
        return VStack(spacing: 18) {
            Spacer()
            Text(model.label ?? "—")
                .font(.system(size: 96, weight: .bold, design: .rounded))
                .foregroundStyle(Palette.dim)
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .padding(.horizontal, 24)
            Text(line.text)
                .font(.title3)
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
            if let progress = line.progress {
                ProgressView(value: progress)
                    .tint(Palette.dim)
                    .frame(width: 220)
                    .accessibilityHidden(true)
            }
            Text("Tieni l'app aperta e il telefono in carica.")
                .font(.subheadline)
                .foregroundStyle(Palette.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
            Spacer()
            Button("Tocca per uscire") { model.isEveningMode = false }
                .buttonStyle(CapsuleButtonStyle(foreground: Palette.dim, fill: .clear, border: Palette.border))
                .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity)
    }
}
