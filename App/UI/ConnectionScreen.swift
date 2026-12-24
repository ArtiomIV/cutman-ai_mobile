import CutmanAppModel
import SwiftUI

/// «Connessione» (N4 first and third phone, N6 first phone): not paired,
/// pairing in progress, or paired with the label and the regia.
struct ConnectionScreen: View {
    @Bindable var model: AppModel

    var body: some View {
        Screen(tab: .connection) {
            if model.pairing.phase == .idle { useRegia }
            if model.pairing.phase != .idle {
                PairingPanel(model: model)
            } else if let record = model.record {
                PairedPanel(model: model, record: record)
            } else {
                NotPairedPanel(model: model)
            }
        }
    }
}

extension ConnectionScreen {
    private var useRegia: some View {
        Card {
            SwitchRow(
                title: "Usa la regia", detail: model.regiaDetail,
                isOn: Binding(
                    get: { model.usesRegia },
                    set: { on in Task { await model.setUsesRegia(on) } }))
                .accessibilityIdentifier("connection.useRegia")
        }
    }
}

/// Never paired (N4, first phone).
private struct NotPairedPanel: View {
    let model: AppModel

    var body: some View {
        StatusPill(text: model.connection.pillText, role: model.connection.role)
        if let explanation = model.connection.explanation {
            // The regia removed this phone: why it is no longer paired.
            Card(border: model.connection.role == .stopped ? Palette.red : Palette.border) {
                Text(explanation)
                    .font(.subheadline)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        Card {
            Text("Collega questo telefono alla regia")
                .font(.headline)
                .foregroundStyle(Palette.text)
            Text("In regia premi «Telefoni» › «Collega telefono…». Comparirà un codice QR.")
                .foregroundStyle(Palette.muted)
            Text("Telefono e PC devono stare sulla stessa rete Wi-Fi.")
                .foregroundStyle(Palette.muted)
        }
        .font(.subheadline)
        Button("Inquadra il QR") { model.openScanner() }
            .buttonStyle(.primary)
            .padding(.top, 8)
    }
}

/// Paired (N6, first phone): the label big, then the evening and the regia.
private struct PairedPanel: View {
    let model: AppModel
    let record: PairingRecord

    var body: some View {
        StatusPill(text: model.connection.pillText, role: model.connection.role)
        if let label = model.connection.label {
            Card {
                Text("Etichetta in questa serata")
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
                Text(label)
                    .font(.system(size: 56, weight: .bold, design: .rounded))
                    .foregroundStyle(Palette.yellow)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .accessibilityLabel("Etichetta \(label)")
                Text("I tuoi video arrivano in regia con questa etichetta.")
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
            }
        } else if let explanation = model.connection.explanation {
            Card(border: model.connection.role == .stopped ? Palette.red : Palette.border) {
                Text(explanation)
                    .font(.subheadline)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if model.connection == .unreachable, let network = model.regiaHotspot {
            // The regia's QR named its hotspot (T16.22): maybe the phone left it.
            Card {
                Text("Rete della regia: «\(network.ssid)»")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.text)
                Text("Se il telefono è uscito dall'hotspot della regia, ricollegalo.")
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Collegati all'hotspot della regia") { Task { await model.joinRegiaHotspot() } }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("hotspot.join")
                Button("Copia password") { Task { await model.copyRegiaHotspotPassword() } }
                    .buttonStyle(.ghost)
            }
        }
        Card {
            InfoLine(title: "Serata", value: model.connection.eventName ?? "—")
            InfoLine(title: "Regia", value: record.regiaName)
            InfoLine(title: "Indirizzo", value: record.hosts.first ?? "—", monospaced: true)
        }
        Button(model.connection.needsNewQR ? "Inquadra il QR nuovo" : "Inquadra un altro QR") {
            model.openScanner()
        }
        .buttonStyle(model.connection.needsNewQR ? .primary : .ghost)
        .padding(.top, 8)
    }
}

/// A `title … value` line of a card.
struct InfoLine: View {
    let title: String
    let value: String
    var monospaced = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                titleText
                Spacer(minLength: 12)
                valueText.multilineTextAlignment(.trailing)
            }
            VStack(alignment: .leading, spacing: 2) {
                titleText
                valueText
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var titleText: some View {
        Text(title).foregroundStyle(Palette.muted)
    }

    private var valueText: some View {
        Text(value)
            .font(monospaced ? .body.monospaced() : .body.weight(.semibold))
            .foregroundStyle(Palette.text)
    }
}

/// The pairing (N4, third phone): the same 4 digits on both screens, then
/// the outcome.
private struct PairingPanel: View {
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
                    text: "In attesa della regia… (\(ItalianFormat.countdown(seconds: left)))", role: .sending)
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
        Button(showsPassword ? "Nascondi" : "Mostra") { showsPassword.toggle() }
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
