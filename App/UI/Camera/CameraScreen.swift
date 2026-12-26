import CutmanAppModel
import CutmanCamera
import SwiftUI
import UniformTypeIdentifiers

/// The only screen: the camera, with everything else over it. It only draws
/// `CameraHost` and `AppModel`.
struct CameraScreen: View {
    @Bindable var host: CameraHost
    let model: AppModel

    /// Where a card wants the live picture (`PictureSlot`).
    @State private var slot = PicturePlace()

    var body: some View {
        GeometryReader { proxy in
            let layout = CameraLayout(
                size: proxy.size, insets: host.place.insets, orientation: host.place.orientation)
            ZStack {
                Color.black
                switch host.access {
                case .explain: page(CameraPermissionsPanel(host: host), layout)
                case .refused: page(CameraRefusedPanel(), layout)
                case .ready: camera(layout)
                }
                if !host.isClean {
                    ShellControls(host: host, model: model, layout: layout)
                        .place(layout.controls)
                        .accessibilityHidden(isCovered)
                }
                SheetsOverCamera(host: host, model: model, layout: layout).zIndex(1)
                    .accessibilityHidden(host.driveVideos?.isCovering == true)
                if let desk = host.driveVideos {
                    DriveVideosOver(host: host, desk: desk, layout: layout).zIndex(2)
                }
            }
        }
        .coordinateSpace(name: PictureSlot.space)
        .ignoresSafeArea()
        .fileImporter(isPresented: $host.isPickingLUT, allowedContentTypes: UTType.cubeFiles) { host.picked($0) }
        .background(ScreenReader { host.screen($0) })
        .background(ButtonsListener(host: host))
        .persistentSystemOverlays(host.isRecording || host.isClean ? .hidden : .automatic)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.camera")
    }

    /// A card or a sheet in front: nothing of the camera answers behind it.
    private var isCovered: Bool { host.cut != nil || host.card != nil || model.sheet != nil }

    /// In place of the picture.
    private func page(_ panel: some View, _ layout: CameraLayout) -> some View {
        panel.warnsOfDrive(host).place(layout.page).accessibilityHidden(isCovered)
    }

    @ViewBuilder
    private func camera(_ layout: CameraLayout) -> some View {
        if let controller = host.controller, !controller.isUnavailable {
            // One picture, live: a card that shows it takes it (over the card).
            let place = host.card?.movesPicture(isLandscape: layout.isLandscape) == true ? slot.rect : nil
            let video = host.isClean ? layout.cleanVideo : layout.video
            CameraPicture(host: host, controller: controller, whole: video.size, room: place?.size, lineTop: layout.topBar.height)
                .frame(width: (place ?? video).width, height: (place ?? video).height)
                .clipShape(RoundedRectangle(cornerRadius: place == nil ? 0 : 12))
                .position(x: (place ?? video).midX, y: (place ?? video).midY)
                .zIndex(place == nil ? 0 : 2)
                .allowsHitTesting(place == nil)
            if host.isClean {
                CleanScreen(host: host, isRecording: controller.state == .recording, picture: video.showing(host.seenPart))
            } else {
                overlay(controller, layout)
            }
        } else {
            page(CameraStartPanel(host: host), layout)
        }
        if let card = host.card, host.cut == nil {
            CameraCardView(host: host, card: card, layout: layout, slot: $slot).warnsOfDrive(host, over: layout).zIndex(1)
        }
        // Also over a camera that did not come back: the video is safe.
        if let cut = host.cut {
            CameraCutCard(host: host, cut: cut, layout: layout).zIndex(3)
        }
    }

    private func overlay(_ controller: CameraController, _ layout: CameraLayout) -> some View {
        Group {
            CameraTopBar(host: host, controller: controller, layout: layout)
                .place(layout.topBar)
            CameraOverlay(host: host, controller: controller, layout: layout)
                .place(layout.overlay)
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
