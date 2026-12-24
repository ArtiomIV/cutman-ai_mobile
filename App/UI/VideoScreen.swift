import AVFoundation
import CutmanAppModel
import CutmanCamera
import Photos
import PhotosUI
import SwiftUI
import UIKit

/// «Video» (N5, first phone): the connection in one line, «Invio
/// automatico», «Scegli dalla galleria», the videos chosen with their state.
struct VideoScreen: View {
    @Bindable var model: AppModel
    @State private var isPickerShown = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var isPreparing = false
    @Environment(\.openURL) private var openURL

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

    var body: some View {
        Screen(tab: .videos) {
            StatusPill(text: model.connection.shortText, role: model.connection.role)
            Card {
                SwitchRow(
                    title: "Invio automatico",
                    detail: model.autoSendDetail,
                    isOn: Binding(
                        get: { model.autoSendSince != nil },
                        set: { on in Task { await model.setAutoSend(on) } }))
                    .disabled(!model.usesRegia)
                Text(AppModel.autoSendKeepOpenHint)
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = model.libraryNotice {
                Card(border: Palette.red) {
                    Text(notice.message)
                        .font(.subheadline)
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Apri Impostazioni") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(.small)
                }
            }
            Button {
                Task {
                    isPreparing = true
                    if await model.prepareToPick() { isPickerShown = true }
                    isPreparing = false
                }
            } label: {
                HStack(spacing: 8) {
                    if isPreparing { ProgressView().tint(Palette.text) }
                    Text("Scegli dalla galleria")
                }
            }
            .buttonStyle(.ghost)
            .disabled(isPreparing)
            Text("SCELTI")
                .font(.footnote.weight(.semibold))
                .tracking(0.8)
                .foregroundStyle(Palette.muted)
                .padding(.top, 6)
                .accessibilityAddTraits(.isHeader)
            if model.items.isEmpty {
                Text("Nessun video scelto. Quelli che scegli, o che registri con l'invio automatico acceso, compaiono qui.")
                    .font(.subheadline)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(model.items) { item in
                        let badge = TransferPresenter.badge(item, isHeld: !model.usesRegia)
                        Button {
                            model.selectedTab = .transfers
                        } label: {
                            Thumbnail(assetID: item.assetID)
                                .aspectRatio(1, contentMode: .fit)
                                .overlay(alignment: .bottomTrailing) {
                                    Text(badge.text)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(badge.role.color)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(Color.black.opacity(0.55), in: Capsule())
                                        .padding(5)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(item.originalName), \(badge.accessibilityText)")
                        .accessibilityHint("Apre Trasferimenti")
                    }
                }
            }
        }
        .photosPicker(
            isPresented: $isPickerShown, selection: $picked, maxSelectionCount: nil, selectionBehavior: .ordered,
            matching: .videos, preferredItemEncoding: .current, photoLibrary: .shared()
        )
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            let identifiers = items.compactMap(\.itemIdentifier)
            picked = []
            Task { await model.addPicked(identifiers) }
        }
    }
}

/// A video's frame from the library, or a dark tile when there is none
/// (no access, the video is gone, the simulator).
struct Thumbnail: View {
    let assetID: String
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Palette.border, Color(red: 0x11 / 255, green: 0x12 / 255, blue: 0x16 / 255)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "video")
                    .foregroundStyle(Palette.dim)
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .task(id: assetID) {
            image = await ThumbnailLoader.image(for: assetID, side: 240)
        }
    }
}

@MainActor
enum ThumbnailLoader {
    /// The first frame of a camera recording, upright.
    private static func frame(of file: URL, side: CGFloat) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: side, height: side)
        guard let image = try? await generator.image(at: .zero).image else { return nil }
        return UIImage(cgImage: image)
    }

    static func image(for assetID: String, side: CGFloat) async -> UIImage? {
        var localIdentifier = assetID
        if let id = StoredRecording.id(assetID: assetID) {
            guard let camera = CameraArchive.live else { return nil }
            if camera.store.hasMovie(id) { return await frame(of: camera.store.movieURL(id), side: side) }
            guard let copy = camera.copyInGallery(id) else { return nil }
            localIdentifier = copy
        }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return nil }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject
        else { return nil }
        let options = PHImageRequestOptions()
        // One answer only (`opportunistic` may answer twice).
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill, options: options
            ) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }
}
