import CutmanAppModel
import SwiftUI

/// «Connessioni»: the regia, whether it is in use, «Invio automatico» and the
/// pairing.
struct ConnectionsSheet: View {
    let model: AppModel

    var body: some View {
        if model.pairing.phase != .idle {
            PairingPanel(model: model)
        } else {
            useRegia
            autoSend
            if let record = model.record {
                PairedPanel(model: model, record: record)
            } else {
                NotPairedPanel(model: model)
            }
        }
    }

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

    private var autoSend: some View {
        Card {
            SwitchRow(
                title: "Invio automatico", detail: model.autoSendDetail,
                isOn: Binding(
                    get: { model.autoSendSince != nil },
                    set: { on in Task { await model.setAutoSend(on) } }))
                .disabled(!model.usesRegia)
                .accessibilityIdentifier("connection.autoSend")
            Text(AppModel.autoSendKeepOpenHint)
                .font(.footnote)
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if model.libraryNotice == .needsFullAccess || model.libraryNotice == .denied, let notice = model.libraryNotice {
                LibraryNoticeCard(notice: notice, isRecording: model.isCameraRecording)
            }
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
