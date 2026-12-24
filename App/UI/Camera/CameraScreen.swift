import CutmanAppModel
import CutmanCamera
import SwiftUI

/// «Camera», the first tab (T16.18, sketches O1-O22). It only draws
/// `CameraHost`.
struct CameraScreen: View {
    @Bindable var host: CameraHost
    let model: AppModel

    private var isLandscape: Bool { host.place.orientation.isLandscape }

    var body: some View {
        GeometryReader { proxy in
            let layout = CameraLayout(
                size: proxy.size, insets: host.place.insets, orientation: host.place.orientation)
            ZStack {
                Color.black
                switch host.access {
                case .explain: CameraPermissionsPanel(host: host)
                case .refused: CameraRefusedPanel()
                case .ready: camera(layout)
                }
                if layout.isLandscape, host.access != .ready { BackButton(model: model, layout: layout) }
            }
        }
        .ignoresSafeArea()
        .background(ScreenReader { host.screen($0) })
        .toolbar(isLandscape || host.isRecording || host.cut != nil ? .hidden : .visible, for: .tabBar)
        .persistentSystemOverlays(host.isRecording ? .hidden : .automatic)
        .sheet(item: $host.sheet) { sheet in
            Group {
                switch sheet {
                case .settings: CameraSettingsSheet(host: host)
                case .transfers: TransfersScreen(model: model) { host.sheet = nil }
                }
            }
            .toasts(model.toast)
            .preferredColorScheme(.dark)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AppTab.camera.screenIdentifier)
    }

    @ViewBuilder
    private func camera(_ layout: CameraLayout) -> some View {
        if let controller = host.controller, !controller.isUnavailable {
            CameraPicture(host: host, controller: controller, size: layout.video.size)
                .place(layout.video)
            Group {
                CameraTopBar(host: host, controller: controller, layout: layout)
                    .place(layout.topBar)
                CameraOverlay(host: host, controller: controller, layout: layout)
                    .place(layout.overlay)
                CameraControls(host: host, controller: controller, model: model, layout: layout)
                    .place(layout.controls)
                if layout.isLandscape {
                    BackButton(model: model, layout: layout).disabled(host.isRecording)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .accessibilityHidden(host.cut != nil)
        } else {
            Group {
                CameraStartPanel(host: host)
                if layout.isLandscape { BackButton(model: model, layout: layout) }
            }
            .accessibilityHidden(host.cut != nil)
        }
        // Also over a camera that did not come back: the video is safe.
        if let cut = host.cut {
            CameraCutCard(host: host, cut: cut, layout: layout)
        }
    }
}

extension CameraController {
    var isUnavailable: Bool {
        if case .unavailable = state { return true }
        return false
    }
}

// MARK: - The picture

private struct CameraPicture: View {
    let host: CameraHost
    let controller: CameraController
    let size: CGSize
    @State private var pinchStart = 1.0

    var body: some View {
        ZStack {
            if let engine = host.driver as? CaptureEngine {
                CameraPreview(engine: engine, rotation: host.rotation)
            }
            #if DEBUG
                if host.driver is FixtureCamera { FixturePicture() }
            #endif
            if controller.state == .off {
                ProgressView("Accendo la fotocamera…").tint(Palette.yellow).foregroundStyle(Palette.muted)
            }
            PreviewTouches(
                tapped: { focus($0, locked: false) }, held: { focus($0, locked: true) },
                pinchBegan: { pinchStart = controller.zoom }, pinched: { host.zoom(to: pinchStart * $0) })
            if let mark = host.focusMark { focusSquare(mark) }
        }
        .clipped()
    }

    private func focus(_ point: CGPoint, locked: Bool) {
        let geometry = PreviewGeometry(frame: PreviewGeometry.sensor, view: size, rotation: host.rotation)
        guard controller.state != .off, let place = geometry.sensorPoint(at: point) else { return }
        Task { await host.focus(at: place, locked: locked) }
    }

    private func focusSquare(_ mark: CameraHost.FocusMark) -> some View {
        let side = 80.0
        let point = PreviewGeometry.viewPoint(of: mark.point, in: size, rotation: host.rotation)
        let x = min(max(point.x, side / 2), size.width - side / 2)
        let y = min(max(point.y, side / 2), size.height - side / 2)
        return ZStack {
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(Palette.yellow, lineWidth: 2)
                .frame(width: side, height: side)
                .position(x: x, y: y)
                .accessibilityHidden(true)
            if controller.isFocusLocked {
                Text("Fuoco ed esposizione bloccati")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.yellow)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
                    .fixedSize()
                    // Whole and never behind the buttons at the bottom.
                    .position(
                        x: min(max(x, 125), size.width - 125),
                        y: y < size.height * 0.6 ? y + side / 2 + 20 : y - side / 2 - 20)
                    .accessibilityIdentifier("camera.focusLocked")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
        .allowsHitTesting(false)
    }
}

// MARK: - Over the picture

/// The notice at the top, the lenses and the padlock (or the format panel)
/// at the bottom.
private struct CameraOverlay: View {
    let host: CameraHost
    let controller: CameraController
    let layout: CameraLayout

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if let notice = host.notice, host.cut == nil {
                    CameraNoticeView(notice: notice) { host.model.selectedTab = .connection }
                        .frame(maxWidth: 520)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                }
                Spacer(minLength: 0)
            }
            VStack(spacing: 10) {
                Spacer(minLength: 0)
                if host.isFormatOpen, !host.isRecording {
                    CameraFormatPanel(host: host, controller: controller, isLandscape: layout.isLandscape)
                } else {
                    lensRow
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: host.notice)
    }

    private var lensRow: some View {
        ZStack {
            LensRow(host: host, controller: controller)
                .frame(maxWidth: .infinity, alignment: layout.isLandscape ? .center : .leading)
            Button {
                Task { await host.toggleFocusLock() }
            } label: {
                Image(systemName: controller.isFocusLocked ? "lock.fill" : "lock.open")
                    .font(.body)
                    .foregroundStyle(controller.isFocusLocked ? Palette.yellow : Palette.text)
                    .frame(width: 44, height: 44)
                    .background(Color.black.opacity(0.7), in: Circle())
            }
            .disabled(controller.state == .off)
            .accessibilityLabel("Blocca fuoco ed esposizione")
            .accessibilityValue(controller.isFocusLocked ? "Bloccati" : "Automatici")
            .accessibilityIdentifier("camera.lock")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }
}

/// The lenses of this phone. While recording, those without the rate in use
/// are dimmed, and say why when touched.
private struct LensRow: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        HStack(spacing: 0) {
            ForEach(controller.capabilities.lenses) { lens in
                let isOn = lens.id == controller.lensID
                let isAllowed = controller.canSelect(lens: lens.id)
                Button {
                    Task { await host.select(lens: lens.id) }
                } label: {
                    Text(CameraWords.lens(isOn ? lens.zoom * controller.zoom : lens.zoom))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(isOn ? Palette.yellow : Palette.text)
                        .frame(width: 48, height: 44)
                        .contentShape(Rectangle())
                }
                .opacity(isAllowed ? 1 : 0.35)
                .accessibilityLabel("Obiettivo \(CameraWords.lens(lens.zoom))")
                .accessibilityHint(isAllowed ? "" : "Non arriva ai fotogrammi al secondo di questa registrazione")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
        .background(Color.black.opacity(0.7), in: Capsule())
    }
}

struct CameraNoticeView: View {
    let notice: CameraNotice
    let connect: () -> Void

    private var color: Color {
        switch notice.tone {
        case .good: Palette.green
        case .warning: Palette.yellow
        case .hot: Palette.orange
        case .bad: Palette.red
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Circle().fill(color).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.text)
                    if let detail = notice.detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(Palette.muted)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("camera.notice")
            if notice.connects {
                Button("Collega", action: connect)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .overlay(Capsule().strokeBorder(Palette.strongBorder))
                    .contentShape(Capsule())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, notice.connects ? 6 : 10)
        .background(Palette.card.opacity(0.95), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(color))
    }
}
