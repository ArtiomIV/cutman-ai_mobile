import AVFoundation
import CutmanAppModel
import CutmanCamera
import SwiftUI

/// In front of the whole camera: the video being watched (S16), and the
/// questions of «Video sul supporto».
struct DriveVideosOver: View {
    let host: CameraHost
    let desk: DriveVideosDesk
    let layout: CameraLayout

    var body: some View {
        ZStack {
            if let watch = desk.watching {
                DriveWatchView(desk: desk, watch: watch, layout: layout, insets: host.place.insets)
                    .id(watch.video.id)
                    .accessibilityHidden(desk.card != nil)
                    .transition(.opacity)
            }
            if let card = desk.card {
                CardOver(isLandscape: layout.isLandscape, bottomInset: host.place.insets.bottom, identifier: "drive.card") {
                    DriveVideoCard(host: host, desk: desk, card: card)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: desk.watching?.video.id)
        .animation(.easeOut(duration: 0.18), value: desk.card)
    }
}

// MARK: - The questions

private struct DriveVideoCard: View {
    let host: CameraHost
    let desk: DriveVideosDesk
    let card: DriveVideosDesk.Card

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch card {
            case .ask(let videos):
                CardTitle(text: DriveVideoWords.askTitle(count: videos.count))
                if let only = DriveVideoWords.onlyCopy(desk.copies, of: videos.count) {
                    Text(only)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.yellow)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("drive.onlyCopy")
                }
                text(DriveVideoWords.askText(videos, desk.copies))
                Button("Elimina", action: desk.confirm)
                    .buttonStyle(CutmanButtonStyle(kind: .destructive))
                    .accessibilityIdentifier("card.done")
                keep(String(localized: "Tieni"))
            case .working:
                HStack(spacing: 12) {
                    ProgressView().tint(Palette.yellow)
                    CardTitle(text: DriveVideoWords.working(desk.shelf.deleting))
                }
                text(String(localized: "Non staccare il supporto."))
            case .partial(let result):
                CardTitle(text: DriveVideoWords.keptTitle(result))
                if !result.deleted.isEmpty { text(String(localized: "Liberati \(ScreenFormat.bytes(result.freedBytes)).")) }
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(result.kept) { kept in
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(DriveVideoWords.when(kept.video.startedAt)) · \(kept.video.fileName)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Palette.text)
                            Text(DriveVideoWords.why(kept.why)).font(.footnote).foregroundStyle(Palette.yellow)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("drive.kept")
                    }
                }
                keep(String(localized: "Ho capito"))
            case .forget(let video):
                CardTitle(text: DriveVideoWords.forgetTitle(video))
                text(DriveVideoWords.forgetText(video))
                Button("Togli dall'elenco", action: desk.forget)
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("card.done")
                keep(String(localized: "Lascia"))
            }
        }
    }

    private func text(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("card.reason")
    }

    private func keep(_ title: String) -> some View {
        Button(title, action: desk.dismiss).buttonStyle(.ghost).accessibilityIdentifier("card.cancel")
    }
}

// MARK: - Watching

private struct DriveWatchView: View {
    let desk: DriveVideosDesk
    let watch: DriveWatch
    let layout: CameraLayout
    let insets: EdgeInsets

    var body: some View {
        ZStack {
            Color.black
            picture.place(layout.isLandscape ? CGRect(origin: .zero, size: layout.size) : layout.video)
            VStack(spacing: 0) {
                top
                Spacer(minLength: 0)
                DriveWatchControls(desk: desk, watch: watch)
            }
            .padding(.top, layout.isLandscape ? 12 : layout.topBar.minY + 10)
            .padding(.bottom, layout.isLandscape ? max(12, insets.bottom) : max(16, insets.bottom))
            .padding(.leading, max(14, insets.leading))
            .padding(.trailing, max(14, insets.trailing))
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, desk.closeVideo)
        .accessibilityIdentifier("screen.driveVideo")
    }

    private var top: some View {
        HStack(spacing: 10) {
            RoundButton(name: String(localized: "Chiudi"), side: 44, action: desk.closeVideo) {
                PlainIcon(.close).frame(width: 20, height: 20)
            }
            .accessibilityIdentifier("watch.close")
            VStack(alignment: .leading, spacing: 1) {
                Text(DriveVideoWords.when(watch.video.startedAt))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.text)
                Text("\(DriveVideoWords.weight(watch.video, isFull: true)) · \(watch.video.driveName)")
                    .font(.caption)
                    .foregroundStyle(Palette.text)
            }
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .background(Palette.glass, in: RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var picture: some View {
        ZStack {
            if watch.state == .opening, let image = desk.shelf.pictures[watch.video.id] {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            }
            PlayerPicture(player: watch.player).accessibilityHidden(true)
            switch watch.state {
            case .stopped(let why):
                VStack(spacing: 6) {
                    Text("Il video si è fermato").font(.headline).foregroundStyle(Palette.text)
                    Text(DriveVideoWords.why(why)).font(.subheadline).foregroundStyle(Palette.yellow)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
                .background(Palette.glass, in: RoundedRectangle(cornerRadius: 14))
                .padding(24)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("watch.stopped")
            case .opening: ProgressView().controlSize(.large).tint(Palette.text)
            case .ready: if watch.isWaiting { ProgressView().controlSize(.large).tint(Palette.text) }
            }
        }
    }
}

/// On its own: it is drawn again ten times a second.
private struct DriveWatchControls: View {
    let desk: DriveVideosDesk
    let watch: DriveWatch

    var body: some View {
        HStack(spacing: 12) {
            Button(action: watch.toggle) {
                PlainIcon(watch.isPlaying ? .pause : .play)
                    .frame(width: 26, height: 26)
                    .foregroundStyle(Palette.background)
                    .frame(width: 52, height: 52)
                    .background(Palette.text, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(watch.state == .ready ? 1 : 0.45)
            .disabled(watch.state != .ready)
            .accessibilityLabel(watch.isPlaying ? String(localized: "Pausa") : String(localized: "Riproduci"))
            .accessibilityIdentifier("watch.play")
            ValueSlider(
                name: String(localized: "Posizione"), value: watch.position, range: 0...max(0.1, watch.length),
                step: max(1, watch.length / 20),
                text: String(localized: "\(DriveVideoWords.length(watch.position)) di \(DriveVideoWords.length(watch.length))"),
                touched: watch.touched, moved: watch.seek, left: watch.left
            )
            .disabled(watch.state != .ready)
            .accessibilityIdentifier("watch.position")
            Text(DriveVideoWords.length(watch.length))
                .condensed(.callout)
                .monospacedDigit()
                .foregroundStyle(Palette.text)
                .accessibilityHidden(true)
            RoundButton(name: String(localized: "Elimina il video"), side: 52, action: desk.askForWatched) {
                PlainIcon(.trash).frame(width: 24, height: 24).foregroundStyle(Palette.danger)
            }
            .disabled(isStopped)
            .opacity(isStopped ? 0.45 : 1)
            .accessibilityIdentifier("watch.delete")
        }
    }

    private var isStopped: Bool {
        if case .stopped = watch.state { true } else { false }
    }
}

/// The picture of a player, whole.
private struct PlayerPicture: UIViewRepresentable {
    let player: AVPlayer

    final class Screen: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
    }

    func makeUIView(context: Context) -> Screen {
        let view = Screen()
        let layer = view.layer as? AVPlayerLayer
        layer?.videoGravity = .resizeAspect
        layer?.player = player
        return view
    }

    func updateUIView(_ view: Screen, context: Context) {}

    static func dismantleUIView(_ view: Screen, coordinator: ()) { (view.layer as? AVPlayerLayer)?.player = nil }
}
