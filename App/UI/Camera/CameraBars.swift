import CutmanAppModel
import CutmanCamera
import SwiftUI

/// Label and regia, the time, the format and the phone (O1, P3, P6).
struct CameraTopBar: View {
    let host: CameraHost
    let controller: CameraController
    let layout: CameraLayout

    var body: some View {
        Group {
            if layout.isLandscape {
                ZStack {
                    HStack(spacing: 10) {
                        regia
                        Spacer(minLength: 0)
                        format
                        phone
                    }
                    timer
                }
                .padding(.horizontal, 14)
            } else {
                VStack(spacing: 0) {
                    ZStack {
                        HStack(spacing: 10) {
                            regia
                            Spacer(minLength: 0)
                            format
                        }
                        timer
                    }
                    .frame(height: 44)
                    HStack(spacing: 14) { phone }
                        .frame(height: 24, alignment: .top)
                }
                .padding(.horizontal, 12)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.6), in: Rectangle())
    }

    /// Nothing of it when the regia is not in use.
    @ViewBuilder
    private var regia: some View {
        if host.model.usesRegia { regiaState }
    }

    private var regiaState: some View {
        HStack(spacing: 8) {
            Text(host.label ?? "—")
                .font(.title3.weight(.heavy))
                .fontWidth(.condensed)
                .foregroundStyle(Palette.yellow)
                .minimumScaleFactor(0.6)
            Circle().fill(host.model.connection.role.dotColor).frame(width: 8, height: 8)
            Text(layout.isLandscape ? CameraWords.regia(host.model.connection) : "Regia")
                .font(.footnote)
                .foregroundStyle(Palette.text)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: layout.isLandscape ? layout.topBar.width * 0.36 : layout.topBar.width * 0.32, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [host.label.map { "Etichetta \($0)" }, CameraWords.regia(host.model.connection)]
                .compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier("camera.regia")
    }

    private var timer: some View {
        TimelineView(.periodic(from: controller.recordingSince ?? .now, by: 1)) { context in
            let seconds = controller.recordingSince.map { context.date.timeIntervalSince($0) } ?? 0
            Text(CameraWords.timer(seconds))
                .font(.body.weight(.semibold).monospaced())
                .foregroundStyle(Palette.text)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    controller.recordingSince == nil ? Color.clear : Palette.red, in: RoundedRectangle(cornerRadius: 5))
                .accessibilityLabel(controller.recordingSince == nil ? "Non registra" : "Registra da \(CameraWords.timer(seconds))")
                .accessibilityIdentifier("camera.timer")
        }
    }

    @ViewBuilder
    private var format: some View {
        let settings = controller.book.current
        let fps = controller.active?.fps ?? settings.wantedFPS
        let text = "\(CameraWords.resolution(settings.resolution)) · \(fps) fps"
        Button {
            host.isFormatOpen.toggle()
        } label: {
            Text(text)
                .font(.footnote.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(host.isFormatOpen ? Palette.yellow : Palette.text)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .disabled(host.isRecording || controller.state == .off)
        .fixedSize()
        .accessibilityLabel("Formato, \(text)")
        .accessibilityHint(host.isRecording ? "Bloccato mentre registri" : "Obiettivo, risoluzione e fotogrammi")
        .accessibilityIdentifier("camera.format")
    }

    /// Stabilization, sound, free space, battery.
    @ViewBuilder
    private var phone: some View {
        if let mode = controller.activeStabilization, mode != .off, controller.state != .off {
            HStack(spacing: 5) {
                SteadyIcon().frame(width: 20, height: 12)
                if !layout.isLandscape { Text(CameraWords.stabilization(mode)) }
            }
            .font(.footnote)
            .foregroundStyle(Palette.text)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Stabilizzazione \(CameraWords.stabilization(mode).lowercased())")
            .accessibilityIdentifier("camera.stabilization")
        }
        if !host.hasMicrophone {
            Image(systemName: "mic.slash.fill")
                .font(.footnote)
                .foregroundStyle(Palette.yellow)
                .accessibilityLabel("Video senza audio")
        }
        if !layout.isLandscape { Spacer(minLength: 0) }
        if let free = host.freeBytes {
            Text("\(ItalianFormat.bytes(free)) liberi")
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(spaceColor)
        }
        if let battery = host.battery {
            Text("\(battery.percent) %")
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(battery.percent <= 20 && !battery.isCharging ? Palette.red : Palette.text)
                .accessibilityLabel("Batteria \(battery.percent) per cento")
        }
    }

    private var spaceColor: Color {
        switch controller.space {
        case .enough: Palette.text
        case .warning: Palette.yellow
        case .stop: Palette.red
        }
    }
}

/// A phone that shakes, as in P3: no symbol of iOS says it lying down.
private struct SteadyIcon: View {
    var body: some View {
        Canvas { context, size in
            let middle = size.height / 2
            let phone = CGRect(x: size.width / 2 - 5, y: middle - 3.5, width: 10, height: 7)
            context.stroke(Path(roundedRect: phone, cornerRadius: 1.5), with: .foreground, lineWidth: 1.4)
            for (index, height) in [4.0, 2.5].enumerated() {
                for side in [-1.0, 1.0] {
                    let x = size.width / 2 + side * (7.2 + Double(index) * 2.4)
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: middle - height))
                    line.addLine(to: CGPoint(x: x, y: middle + height))
                    context.stroke(line, with: .foreground, lineWidth: 1.2)
                }
            }
        }
    }
}

/// Record, the queue, the settings: below the picture, or at its side.
struct CameraControls: View {
    let host: CameraHost
    let controller: CameraController
    let model: AppModel
    let layout: CameraLayout

    var body: some View {
        if layout.isLandscape {
            ZStack {
                settings.frame(maxHeight: .infinity, alignment: .top).padding(.top, 18)
                record
                if model.usesRegia {
                    transfers.frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 18)
                }
            }
        } else {
            ZStack {
                if model.usesRegia {
                    transfers.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 20)
                }
                record
                settings.frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.7), in: Rectangle())
        }
    }

    private var record: some View {
        let isOn = controller.state == .recording
        return Button {
            Task { await host.toggleRecording() }
        } label: {
            ZStack {
                Circle().strokeBorder(Color.white, lineWidth: 4)
                if host.isClosing || host.isStarting {
                    ProgressView().tint(Palette.text)
                } else {
                    RoundedRectangle(cornerRadius: isOn ? 6 : 30)
                        .fill(Palette.red)
                        .frame(width: isOn ? 28 : 58, height: isOn ? 28 : 58)
                }
            }
            .frame(width: CameraLayout.recordSide, height: CameraLayout.recordSide)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isOn && !host.canRecord)
        .opacity(isOn || host.canRecord || host.isClosing || host.isStarting ? 1 : 0.4)
        .animation(.easeOut(duration: 0.15), value: isOn)
        .accessibilityLabel(host.isClosing ? "Salvo il video" : isOn ? "Ferma" : "Registra")
        .accessibilityIdentifier("camera.record")
    }

    /// Over the camera, also while it records: the session stays open.
    private var transfers: some View {
        let count = model.liveItemCount
        return Button {
            host.sheet = .transfers
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up").font(.subheadline.weight(.semibold))
                Text("\(count)").font(.subheadline.weight(.bold)).monospacedDigit()
            }
            .foregroundStyle(Palette.text)
            .frame(width: 70, height: 44)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Trasferimenti")
        .accessibilityValue(count == 0 ? "nessun video in coda" : "\(count) video in coda")
        .accessibilityIdentifier("camera.transfers")
    }

    private var settings: some View {
        Button {
            host.isFormatOpen = false
            host.sheet = .settings
        } label: {
            Image(systemName: "gearshape")
                .font(.body)
                .foregroundStyle(Palette.text)
                .frame(width: 44, height: 44)
                .background(Palette.card, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(host.isRecording)
        .accessibilityLabel("Impostazioni della camera")
        .accessibilityIdentifier("camera.settings")
    }
}

/// Landscape has no tab bar: the arrow goes to «Video».
struct BackButton: View {
    let model: AppModel
    let layout: CameraLayout

    var body: some View {
        Button {
            model.selectedTab = .videos
        } label: {
            Image(systemName: "chevron.left")
                .font(.body.weight(.semibold))
                .foregroundStyle(Palette.text)
                .frame(width: 44, height: 44)
                .background(Palette.card, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Vai a Video")
        .accessibilityIdentifier("camera.back")
        .padding(.bottom, 18)
        .place(layout.backStrip, alignment: .bottom)
    }
}
