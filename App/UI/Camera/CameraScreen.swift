import CutmanAppModel
import CutmanCamera
import SwiftUI
import UniformTypeIdentifiers

/// «Camera», the first tab (T16.18, sketches O1-O22). It only draws
/// `CameraHost`.
struct CameraScreen: View {
    @Bindable var host: CameraHost
    let model: AppModel

    /// Where a card wants the live picture (`PictureSlot`).
    @State private var slot = PicturePlace()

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
        .coordinateSpace(name: PictureSlot.space)
        .ignoresSafeArea()
        .fileImporter(isPresented: $host.isPickingLUT, allowedContentTypes: UTType.cubeFiles) { host.picked($0) }
        .background(ScreenReader { host.screen($0) })
        .toolbar(isLandscape || host.isRecording || isCovered || host.isClean ? .hidden : .visible, for: .tabBar)
        .persistentSystemOverlays(host.isRecording || host.isClean ? .hidden : .automatic)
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

    /// A card in front: nothing of the camera answers behind it.
    private var isCovered: Bool { host.cut != nil || host.card != nil }

    @ViewBuilder
    private func camera(_ layout: CameraLayout) -> some View {
        if let controller = host.controller, !controller.isUnavailable {
            // One picture, live: a card that shows it takes it (over the card).
            let place = host.card?.showsPicture == true ? slot.rect : nil
            let video = host.isClean ? layout.cleanVideo : layout.video
            CameraPicture(host: host, controller: controller, size: video.size.filling(place?.size), room: place?.size)
                .frame(width: (place ?? video).width, height: (place ?? video).height)
                .clipShape(RoundedRectangle(cornerRadius: place == nil ? 0 : 12))
                .position(x: (place ?? video).midX, y: (place ?? video).midY)
                .zIndex(place == nil ? 0 : 2)
                .allowsHitTesting(place == nil)
                .accessibilityHidden(host.isClean)
            if host.isClean {
                CleanScreen(host: host, isRecording: controller.state == .recording, picture: video)
            } else {
                controls(controller, layout)
            }
        } else {
            Group {
                CameraStartPanel(host: host)
                if layout.isLandscape { BackButton(model: model, layout: layout) }
            }
            .accessibilityHidden(isCovered)
        }
        if let card = host.card, host.cut == nil {
            CameraCardView(host: host, card: card, layout: layout, slot: $slot).zIndex(1)
        }
        // Also over a camera that did not come back: the video is safe.
        if let cut = host.cut {
            CameraCutCard(host: host, cut: cut, layout: layout).zIndex(3)
        }
    }

    private func controls(_ controller: CameraController, _ layout: CameraLayout) -> some View {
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
        .accessibilityHidden(isCovered)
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
    /// What a card shows of it; `nil` = all, over the screen.
    let room: CGSize?
    @State private var pinchStart = 1.0

    var body: some View {
        ZStack {
            if let engine = host.driver as? CaptureEngine {
                CameraPreview(engine: engine, rotation: host.rotation)
            }
            #if DEBUG
                if let camera = host.driver as? FixtureCamera {
                    if let layer = camera.layer {
                        CameraPreview(engine: layer, rotation: host.rotation)
                    } else {
                        FixturePicture(camera: camera)
                    }
                }
            #endif
            if controller.state == .off {
                // On a card, not over the last picture of before.
                if room != nil { Color.black }
                CameraOpening()
            }
            PreviewTouches(
                tapped: { focus($0, locked: false) }, held: { focus($0, locked: true) },
                pinchBegan: { pinchStart = controller.zoom }, pinched: { host.zoom(to: pinchStart * $0) })
            if let mark = host.focusMark, room == nil, !host.isClean { focusSquare(mark) }
            if let comparison = controller.comparison { split(comparison) }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    /// The picture is already split by the camera, in the middle.
    private func split(_ comparison: Comparison) -> some View {
        ZStack {
            Rectangle().fill(Palette.text).frame(width: 2)
            if let room {
                HStack {
                    Text(comparison.left)
                    Spacer()
                    Text(comparison.right)
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.text)
                .shadow(color: .black, radius: 2)
                .padding(10)
                .frame(width: room.width, height: room.height, alignment: .top)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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
            Group {
                if mark.isLightOnly {
                    Image(systemName: "sun.max").font(.system(size: 34, weight: .medium)).foregroundStyle(Palette.yellow)
                } else {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.yellow, lineWidth: 2)
                }
            }
            .frame(width: side, height: side)
            .position(x: x, y: y)
            .accessibilityHidden(true)
            if controller.isFocusLocked {
                Text(mark.isLightOnly ? "Esposizione bloccata" : "Fuoco ed esposizione bloccati")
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

    private var hasBars: Bool { controller.aids.audio && host.card == nil }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if hasBars, layout.isLandscape {
                AudioBars(host: host, controller: controller, isVertical: true).padding(8)
            }
            VStack(spacing: 0) {
                if hasBars, !layout.isLandscape {
                    AudioBars(host: host, controller: controller, isVertical: false)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                }
                if let notice = host.notice, host.cut == nil {
                    CameraNoticeView(notice: notice) {
                        Task { await host.undoPreset() }
                    }
                        .frame(maxWidth: 520)
                        // Not over the bars.
                        .padding(.horizontal, hasBars && layout.isLandscape ? 68 : 12)
                        .padding(.top, 8)
                }
                if let comparison = controller.comparison, host.card == nil { labels(comparison) }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 10) {
                Spacer(minLength: 0)
                switch host.panel {
                case .format where !host.isRecording:
                    CameraFormatPanel(host: host, controller: controller, isLandscape: layout.isLandscape)
                case .lut:
                    LUTPanel(host: host, controller: controller, isLandscape: layout.isLandscape)
                case .pro:
                    ProPanel(
                        host: host, controller: controller, isLandscape: layout.isLandscape,
                        isNarrow: layout.overlay.width < 600)
                case .presets:
                    PresetPanel(host: host, controller: controller, isLandscape: layout.isLandscape)
                case .aids:
                    AidsPanel(host: host, controller: controller, isLandscape: layout.isLandscape)
                default:
                    if !layout.isLandscape { HStack { lenses; Spacer(minLength: 8); padlock }.padding(.horizontal, 12) }
                }
                // Upright there is room for both: the panel opens over the
                // pills, and a second tap closes it.
                if !layout.isLandscape {
                    CameraPills(host: host, controller: controller)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                } else if host.panel == nil || (host.panel == .format && host.isRecording) {
                    HStack(spacing: 8) {
                        CameraPills(host: host, controller: controller)
                        Spacer(minLength: 0)
                        lenses
                        Spacer(minLength: 0)
                        padlock
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: host.notice)
    }

    /// On the two sides of the line, in the middle of the video.
    private func labels(_ comparison: Comparison) -> some View {
        HStack(spacing: 24) {
            Text(comparison.left).frame(maxWidth: .infinity, alignment: .trailing)
            Text(comparison.right).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(Palette.text)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .shadow(color: .black, radius: 2)
        .padding(.top, 10)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("camera.comparison")
    }

    private var lenses: some View { LensRow(host: host, controller: controller) }

    private var padlock: some View {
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
        .accessibilityLabel(controller.isFixed(.focus) ? "Blocca l'esposizione" : "Blocca fuoco ed esposizione")
        .accessibilityValue(controller.isFocusLocked ? "Bloccati" : "Automatici")
        .accessibilityIdentifier("camera.lock")
    }
}

extension CGSize {
    /// The same shape, as large as it takes to fill `room`.
    fileprivate func filling(_ room: CGSize?) -> CGSize {
        guard let room, width > 0, height > 0 else { return self }
        let scale = max(room.width / width, room.height / height)
        return CGSize(width: width * scale, height: height * scale)
    }
}

/// The ways to the panels (O1, O6): yellow when it is not how the phone would
/// do. Which one is in use is in the panel, never here: it took the room of
/// the lenses. VoiceOver hears it.
struct CameraPills: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        HStack(spacing: 8) {
            pill(
                "LUT", .lut, isOn: controller.book.current.lutID != nil, value: host.lutInUse ?? "Nessuno",
                id: "camera.pill.lut", warning: host.lutWarning)
            pill("PRO", .pro, isOn: host.isAnythingFixed, value: host.fixedText, id: "camera.pill.pro")
            pill(
                "Preset", .presets, isOn: controller.book.active != nil, value: host.presetSpoken,
                id: "camera.pill.preset")
            pill("Aiuti", .aids, isOn: controller.aids != CameraAids(), id: "camera.pill.aids", icon: "eye")
            clean
        }
        .fixedSize()
    }

    private var clean: some View {
        Button {
            host.hideControls()
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.text)
                .frame(width: 44, height: 44)
                .background(Color.black.opacity(0.7), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(controller.state == .off)
        .accessibilityLabel("Solo l'immagine")
        .accessibilityHint("Nasconde tutti i comandi")
        .accessibilityIdentifier("camera.clean")
    }

    private func pill(
        _ title: String, _ panel: CameraHost.Panel, isOn: Bool, value: String = "", id: String,
        icon: String? = nil, warning: String? = nil
    ) -> some View {
        let isOpen = host.panel == panel
        return Button {
            host.panel = isOpen ? nil : panel
        } label: {
            HStack(spacing: 5) {
                if warning != nil { Image(systemName: "exclamationmark.triangle.fill") }
                if let icon { Image(systemName: icon) } else { Text(title) }
            }
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(warning != nil ? Palette.orange : isOn ? Palette.yellow : Palette.text)
                .padding(.horizontal, icon == nil ? 14 : 0)
                .frame(minWidth: 44, minHeight: 44)
                .background(Color.black.opacity(0.7), in: Capsule())
                .overlay(Capsule().strokeBorder(isOpen ? Palette.yellow : .clear))
                .contentShape(Capsule())
                // Said by the button: a word of its own would lie over it.
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .disabled(controller.state == .off)
        .accessibilityLabel(title)
        .accessibilityValue(warning.map { "\(value), \($0)" } ?? value)
        .accessibilityHint(isOpen ? "Chiude i comandi" : "Apre i comandi")
        .accessibilityIdentifier(id)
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
    let undo: () -> Void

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
            if notice.action == .undo { button("Annulla", undo).accessibilityIdentifier("camera.undo") }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, notice.action != nil ? 6 : 10)
        .background(Palette.card.opacity(0.95), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(color))
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .overlay(Capsule().strokeBorder(Palette.strongBorder))
            .contentShape(Capsule())
    }
}
