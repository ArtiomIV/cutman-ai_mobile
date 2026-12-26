import CutmanAppModel
import CutmanProtocol
import SwiftUI

/// «Connessioni» (Q1reg, T1): the phone and the regia, what is going on between
/// them, whether it is in use, «Invio automatico» and the QR.
struct ConnectionsSheet: View {
    let model: AppModel
    let isLandscape: Bool

    /// What makes a row come or go, or its words change.
    static func rows(_ model: AppModel) -> AnyHashable {
        [
            model.pairing.phase, model.connection, model.regiaSending == nil, model.regiaHotspot, model.usesRegia, model.autoSendDetail, model.libraryNotice,
        ] as [AnyHashable]
    }

    var body: some View {
        if model.pairing.phase != .idle {
            PairingPanel(model: model)
        } else {
            ConnectionState(model: model, isLandscape: isLandscape)
            if model.connection == .unreachable, let network = model.regiaHotspot {
                HotspotCard(model: model, network: network)
            }
            useRegia
            autoSend
            if let notice = model.libraryNotice, notice == .onlyTheApp || notice == .denied {
                LibraryNoticeCard(notice: notice, isRecording: model.isCameraRecording)
            }
            scan
        }
    }

    private var useRegia: some View {
        SwitchCard(
            title: String(localized: "Usa la regia"), detail: model.regiaDetail,
            isOn: Binding(get: { model.usesRegia }, set: { on in Task { await model.setUsesRegia(on) } })
        ) { PlainIcon(.film) }
        .accessibilityIdentifier("connection.useRegia")
    }

    private var autoSend: some View {
        SwitchCard(
            title: String(localized: "Invio automatico"), detail: model.autoSendDetail,
            isOn: Binding(get: { model.autoSendSince != nil }, set: { on in Task { await model.setAutoSend(on) } })
        ) { SendIcon(isSending: false) }
        .disabled(!model.usesRegia)
        .accessibilityIdentifier("connection.autoSend")
    }

    /// The scanner needs the camera: not while it records.
    private var scan: some View {
        Button {
            model.openScanner()
        } label: {
            HStack(spacing: 10) {
                PlainIcon(.qr).frame(width: 22, height: 22)
                Text(model.isCameraRecording
                        ? String(localized: "Inquadra il QR: dopo la ripresa") : String(localized: "Inquadra il QR"))
            }
        }
        .buttonStyle(model.connection.needsQR ? .primary : .ghost)
        .disabled(model.isCameraRecording)
        .accessibilityIdentifier("connection.scan")
    }
}

/// The large drawing with its words. The drawing stays the same view while the
/// state changes: its animation tells the change.
private struct ConnectionState: View {
    let model: AppModel
    let isLandscape: Bool

    private var connection: ConnectionStatus { model.connection }

    /// Red only when somebody must do something: the drawing tells the rest.
    private var isRed: Bool { [.pairingLost, .identityChanged].contains(connection) }

    var body: some View {
        let sending = model.regiaSending
        VStack(spacing: 4) {
            drawing(RegiaLink(connection, sending: sending))
                // The camera has the phone for itself.
                .iconsStill(model.isCameraRecording)
                .padding(.bottom, 10)
            Text(sending?.headline ?? connection.headline)
                .font(.title2.weight(.semibold))
                .fontWidth(.condensed)
                .foregroundStyle(isRed ? Palette.red : Palette.text)
            // Never «Wi-» at the end of a line.
            Text((sending?.detail ?? connection.detail).replacing("Wi-Fi", with: "Wi\u{2011}Fi"))
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("connection.state")
    }

    /// As wide as the sheet; lying down lower, for what is under it (T3).
    @ViewBuilder
    private func drawing(_ link: RegiaLink) -> some View {
        if isLandscape {
            RegiaDrawing(link: link).frame(height: 136)
        } else {
            RegiaDrawing(link: link).aspectRatio(RegiaDrawingView.grid, contentMode: .fit)
        }
    }
}

/// The regia's QR named its hotspot (T16.22): maybe the phone left it.
private struct HotspotCard: View {
    let model: AppModel
    let network: HotspotNetwork

    var body: some View {
        Card {
            Text("Rete della regia: «\(network.ssid)»")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.text)
            Button("Collegati all'hotspot della regia") { Task { await model.joinRegiaHotspot() } }
                .buttonStyle(.primary)
                .accessibilityIdentifier("hotspot.join")
            Button("Copia password") { Task { await model.copyRegiaHotspotPassword() } }
                .buttonStyle(.ghost)
        }
    }
}
