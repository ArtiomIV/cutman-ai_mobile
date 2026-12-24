import AVFoundation
import CutmanCamera
import Photos
import SwiftUI
import UIKit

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
