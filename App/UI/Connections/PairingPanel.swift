import CutmanAppModel
import SwiftUI

/// The pairing (N4, third phone): the same 4 digits on both screens, then
/// the outcome.
struct PairingPanel: View {
    let model: AppModel

    var body: some View {
        switch model.pairing.phase {
        case .connecting:
            HStack(spacing: 12) {
                ProgressView().tint(Palette.yellow)
                Text("Cerco la regia…").foregroundStyle(Palette.text)
            }
            .padding(.vertical, 24)
            Button("Annulla") { model.cancelPairing() }
                .buttonStyle(.ghost)
        case .joinNetworkByHand(let ssid):
            JoinByHandPanel(model: model, ssid: ssid)
        case .waiting(let code, let expiresAt):
            Text("Sullo schermo della regia deve esserci **lo stesso numero**. Se è diverso, premi Annulla.")
                .font(.subheadline)
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Text(code)
                .font(.system(size: 64, weight: .medium, design: .monospaced))
                .tracking(10)
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
                .accessibilityLabel("Numero di controllo \(code.map(String.init).joined(separator: " "))")
                .accessibilityIdentifier("pairing.code")
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, expiresAt.timeIntervalSince(context.date))
                StatusPill(
                    text: String(localized: "In attesa della regia… (\(ScreenFormat.countdown(seconds: left)))"), role: .sending)
            }
            // Its room is kept: the screen does not move when it shows.
            Text(PairingFlow.otherKeyNote)
                .font(.subheadline)
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .opacity(model.pairing.waitingNote == nil ? 0 : 1)
                .accessibilityHidden(model.pairing.waitingNote == nil)
                .padding(.top, 8)
            Button("Annulla") { model.cancelPairing() }
                .buttonStyle(.ghost)
                // Accepted and being saved: too late to cancel.
                .disabled(model.pairing.isFinishing)
                .padding(.top, 24)
        default:
            if let outcome = model.pairing.phase.outcome {
                Card(border: outcome.role.color) {
                    Label {
                        Text(outcome.title).font(.title3.weight(.semibold))
                    } icon: {
                        Image(systemName: outcome.role == .delivered ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(outcome.role.color)
                    }
                    .foregroundStyle(Palette.text)
                    Text(outcome.message)
                        .font(.subheadline)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                if outcome.role == .delivered {
                    Button("Fatto") { model.pairing.dismiss() }
                        .buttonStyle(.primary)
                        .padding(.top, 8)
                } else {
                    Button("Inquadra un QR nuovo") {
                        model.pairing.dismiss()
                        model.openScanner()
                    }
                    .buttonStyle(.primary)
                    .padding(.top, 8)
                    Button("Chiudi") { model.pairing.dismiss() }
                        .buttonStyle(.ghost)
                }
            }
        }
    }
}

/// T16.22: iOS did not join the regia's hotspot; the user does it in
/// Settings. The phone keeps looking for the regia meanwhile.
private struct JoinByHandPanel: View {
    let model: AppModel
    let ssid: String
    @State private var showsPassword = false

    var body: some View {
        Text("Collegati alla rete «\(ssid)»")
            .font(.title3.weight(.semibold))
            .foregroundStyle(Palette.text)
        Card {
            Text("1. Apri Impostazioni › Wi-Fi.")
            Text("2. Scegli «\(ssid)».")
            Text("3. Incolla la password e torna qui.")
        }
        .font(.subheadline)
        .foregroundStyle(Palette.text)
        Button("Copia password") { Task { await model.copyJoiningPassword() } }
            .buttonStyle(.primary)
            .accessibilityIdentifier("hotspot.copy")
        if showsPassword, let password = model.pairing.passwordToJoinByHand {
            // Shown to be read, not selectable: «Copia password» copies it
            // to this device only, for 2 minutes.
            Text(password.revealed)
                .font(.body.monospaced())
                .foregroundStyle(Palette.text)
                .accessibilityLabel("Password")
        }
        Button(showsPassword ? String(localized: "Nascondi") : String(localized: "Mostra")) { showsPassword.toggle() }
            .buttonStyle(.ghost)
        HStack(spacing: 12) {
            ProgressView().tint(Palette.yellow)
            Text("Cerco la regia…").foregroundStyle(Palette.muted)
        }
        .font(.subheadline)
        .padding(.vertical, 8)
        Text("Se sei già su «\(ssid)»: Impostazioni › CutManAI › Rete locale deve essere attiva.")
            .font(.footnote)
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
        Button("Annulla") { model.cancelPairing() }
            .buttonStyle(.ghost)
    }
}
