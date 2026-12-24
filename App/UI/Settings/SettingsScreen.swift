import CutmanAppModel
import CutmanProtocol
import SwiftUI

/// «Impostazioni».
struct SettingsScreen: View {
    @Bindable var model: AppModel
    let camera: CameraHost
    let close: () -> Void
    @State private var showsCamera = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle(AppSheet.settings.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Chiudi", action: close) } }
            .accessibilityIdentifier(AppSheet.settings.screenIdentifier)
            .navigationDestination(isPresented: $showsCamera) { CameraSettingsScreen(host: camera) }
            // Fixtures: straight to a page of the camera.
            .onAppear { if camera.firstPage != nil { showsCamera = true } }
        }
        .tint(Palette.yellow)
    }

    private var content: some View {
        Group {
            Button {
                showsCamera = true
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
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.camera")
            Card {
                SwitchRow(
                    title: "Modalità serata",
                    detail: "Schermo acceso e scurito, app aperta. Il modo più affidabile: tieni il telefono in carica.",
                    isOn: Binding(get: { model.isEveningMode }, set: { model.setEveningMode($0) }))
            }
            if let record = model.record {
                Card {
                    InfoLine(title: "Regia", value: record.regiaName)
                    InfoLine(title: "Indirizzo", value: record.hosts.first ?? "—", monospaced: true)
                }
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
