import CutmanAppModel
import SwiftUI

/// Record with the ways to the three sheets around it (Q1, Q5): under the
/// picture, or at its side. There also without a camera to record with.
struct ShellControls: View {
    let host: CameraHost
    @Bindable var model: AppModel
    let layout: CameraLayout

    var body: some View {
        if layout.isLandscape {
            ZStack {
                VStack(spacing: 14) {
                    settings
                    connections
                    Spacer(minLength: 0)
                    transfers
                }
                .padding(.vertical, 18)
                RecordButton(host: host)
            }
        } else {
            ZStack {
                HStack(spacing: 10) {
                    transfers
                    Spacer(minLength: 0)
                    connections
                    settings
                }
                .padding(.leading, 24)
                .padding(.trailing, 16)
                RecordButton(host: host)
            }
            .frame(height: CameraLayout.band - 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(layout.isBandOverPicture ? Palette.glass : Color.black)
        }
    }

    /// How many are still to be sent; nothing about it with the regia off.
    private var transfers: some View {
        let count = model.usesRegia ? model.liveItemCount : 0
        return RoundButton(name: AppSheet.transfers.title) {
            model.sheet = .transfers
        } icon: {
            SendIcon(isSending: model.isSending).frame(width: 26, height: 26)
        }
        // Before the badge: after it they would tell it to VoiceOver.
        .accessibilityValue(
            [
                count == 0 ? String(localized: "nessun video in coda") : String(localized: "\(count) video in coda"),
                model.sendsByHand ? String(localized: "invio a mano") : nil,
            ].compactMap(\.self).joined(separator: ", "))
        .accessibilityIdentifier("camera.transfers")
        .overlay(alignment: .topTrailing) {
            if count > 0 {
                Text("\(count)")
                    .font(.footnote.weight(.bold))
                    .fontWidth(.condensed)
                    .monospacedDigit()
                    .foregroundStyle(Palette.background)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(Palette.yellow, in: Capsule())
                    .offset(x: 4, y: -4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) {
            // Discreet: the videos do not go by themselves.
            if model.sendsByHand {
                Text("a mano")
                    .font(.caption2.weight(.semibold))
                    .fontWidth(.condensed)
                    .foregroundStyle(Palette.text)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Palette.border, in: Capsule())
                    .offset(y: 7)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
    }

    private var connections: some View {
        RoundButton(name: AppSheet.connections.title) {
            model.sheet = .connections
        } icon: {
            RegiaIcon(state: RegiaRope(model.connection)).frame(width: 28, height: 28)
        }
        .accessibilityValue(model.connection.headline)
        .accessibilityIdentifier("camera.connections")
    }

    private var settings: some View {
        RoundButton(name: AppSheet.settings.title) {
            model.sheet = .settings
        } icon: {
            SettingsIcon(isOpen: model.sheet == .settings).frame(width: 26, height: 26)
        }
        .accessibilityIdentifier("camera.settings")
    }
}

extension RegiaRope {
    /// It vibrates while the phone goes on asking by itself; it hangs when only
    /// the operator can tie it again.
    init(_ connection: ConnectionStatus) {
        switch connection {
        case .connected: self = .connected
        case .off, .notPaired, .pairingLost: self = .off
        case .checking, .notInEvening, .noEvening, .unreachable, .regiaProblem, .identityChanged: self = .searching
        }
    }
}

private struct RecordButton: View {
    let host: CameraHost

    var body: some View {
        let isOn = host.controller?.state == .recording
        let isBusy = host.isClosing || host.isStarting
        return Button {
            Task { await host.toggleRecording() }
        } label: {
            ZStack {
                Circle().strokeBorder(Palette.text, lineWidth: 4)
                if isBusy {
                    ProgressView().tint(Palette.text)
                } else {
                    RoundedRectangle(cornerRadius: isOn ? 7 : 30)
                        .fill(Palette.red)
                        .frame(width: isOn ? 30 : 60, height: isOn ? 30 : 60)
                }
            }
            .frame(width: CameraLayout.recordSide, height: CameraLayout.recordSide)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isOn && !host.canRecord)
        .opacity(isOn || host.canRecord || isBusy ? 1 : 0.4)
        .animation(.easeOut(duration: 0.15), value: isOn)
        .accessibilityLabel(host.isClosing ? String(localized: "Salvo il video") : isOn ? String(localized: "Ferma") : String(localized: "Registra"))
        .accessibilityIdentifier("camera.record")
    }
}
