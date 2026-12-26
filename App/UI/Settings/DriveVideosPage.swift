import CutmanAppModel
import CutmanCamera
import SwiftUI

/// «Video sul supporto» (S15, S17, S18): what the app recorded on the drive
/// that is connected, to watch and to delete.
struct DriveVideosPage: View {
    let host: CameraHost
    let desk: DriveVideosDesk
    @Environment(\.verticalSizeClass) private var height

    private var storage: TakeStorage { desk.storage }

    var body: some View {
        VStack(alignment: .leading, spacing: SheetSize.gap) {
            if !storage.isSupported {
                SettingsNote(text: String(localized: "Questo iPhone non usa supporti esterni."))
            } else if storage.access != .granted {
                SettingsNote(text: String(localized: "Per vedere i video serve il permesso: lo dai in «Dove salvare»."))
            } else if storage.drives.isEmpty {
                notConnected
            } else if host.isRecording || host.isStarting {
                SettingsNote(text: String(localized: "Stai registrando: i video del supporto si vedono dopo la ripresa."))
            } else if let videos = desk.shelf.videos {
                DriveVideosHeader(desk: desk, videos: videos)
                if videos.isEmpty {
                    Text("Nessun video di CutManAI su questo supporto.")
                        .font(.callout)
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("drive.empty")
                } else {
                    grid(videos)
                }
                Text("Qui ci sono solo i video registrati da CutManAI: gli altri file del supporto non si vedono e non si toccano.")
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                // The last row comes out from under the button.
                if desk.isSelecting { Color.clear.frame(height: 56) }
            } else {
                HStack(spacing: 10) {
                    ProgressView().tint(Palette.yellow)
                    Text("Cerco i video sul supporto…").font(.subheadline).foregroundStyle(Palette.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(40)
                .accessibilityElement(children: .combine)
            }
        }
        .task { await desk.opened() }
        .onDisappear { desk.closed() }
        .onChange(of: storage.drives) { Task { await desk.drivesChanged() } }
        .onChange(of: host.isRecording || host.isStarting) { Task { await desk.shelf.refresh() } }
    }

    private func grid(_ videos: [DriveVideo]) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: height == .compact ? 3 : 2),
            spacing: 10
        ) {
            ForEach(videos) { DriveVideoTile(desk: desk, video: $0) }
        }
    }

    private var notConnected: some View {
        Card {
            HStack(spacing: 14) {
                PlainIcon(.usb).frame(width: 24, height: 24).foregroundStyle(Palette.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Supporto non collegato").font(.callout.weight(.semibold)).foregroundStyle(Palette.text)
                    Text("Collegalo alla porta USB-C del telefono: i suoi video compaiono qui da soli.")
                        .font(.footnote)
                        .foregroundStyle(Palette.muted)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("drive.notConnected")
        }
    }
}

/// The name of the storage, what the app has there, and «Seleziona».
private struct DriveVideosHeader: View {
    let desk: DriveVideosDesk
    let videos: [DriveVideo]

    var body: some View {
        let drives = desk.storage.drives, only = drives.count == 1 ? drives.first : nil
        Card {
            HStack(spacing: 12) {
                PlainIcon(.usb).frame(width: 24, height: 24).foregroundStyle(Palette.text).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(drives.map(\.name).joined(separator: ", "))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(2)
                    Text(
                        DriveVideoWords.summary(
                            count: videos.count { !$0.isOnlyNote }, bytes: desk.shelf.bytes, free: only?.freeBytes)
                    )
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("drive.summary")
                Spacer(minLength: 0)
                if desk.isSelecting || videos.contains(where: \.isDeletable) {
                    Button(desk.isSelecting ? String(localized: "Fine") : String(localized: "Seleziona")) {
                        desk.select(!desk.isSelecting)
                    }
                    .buttonStyle(PanelPillStyle(fill: Palette.border))
                    .fixedSize()
                    .accessibilityIdentifier("drive.select")
                }
            }
            if let free = only?.freeBytes { bar(free) }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// Ours, of the room there would be without them.
    private func bar(_ free: Int64) -> some View {
        let bytes = Double(desk.shelf.bytes), share = bytes / max(1, bytes + Double(free))
        return GeometryReader { area in
            Palette.track
            Palette.yellow.frame(width: bytes == 0 ? 0 : max(3, area.size.width * share))
        }
        .frame(height: 6)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}

private struct DriveVideoTile: View {
    let desk: DriveVideosDesk
    let video: DriveVideo
    @Environment(\.dynamicTypeSize) private var typeSize

    private var isPicked: Bool { desk.isPicked(video) }
    private var isOff: Bool { video.isOnlyNote || desk.isSelecting && !video.isDeletable }

    var body: some View {
        Button { desk.tap(video) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Color.black
                    .frame(height: 92)
                    .overlay { picture }
                    .clipped()
                    .overlay(alignment: .bottomTrailing) { length }
                    .overlay(alignment: .topLeading) { if desk.isSelecting, video.isDeletable { check } }
                VStack(alignment: .leading, spacing: 2) {
                    Text(DriveVideoWords.when(video.startedAt))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.text)
                    Text(DriveVideoWords.line(video))
                        .font(.caption)
                        .foregroundStyle(video.state == .ready ? Palette.muted : Palette.yellow)
                }
                .multilineTextAlignment(.leading)
                // Three in a row are narrow: a line each, or the tiles have
                // different heights.
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(isOff ? 0.6 : 1)
            .background(Palette.card)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isPicked ? Palette.yellow : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [
                DriveVideoWords.when(video.startedAt), DriveVideoWords.line(video), video.seconds.map(DriveVideoWords.length),
            ].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("drive.video.\(video.fileName)")
    }

    @ViewBuilder
    private var picture: some View {
        if let image = desk.shelf.pictures[video.id] {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
        } else {
            PlainIcon(.film).frame(width: 28, height: 28).foregroundStyle(Palette.dim)
        }
    }

    @ViewBuilder
    private var length: some View {
        if let seconds = video.seconds {
            Text(DriveVideoWords.length(seconds))
                .condensed(.footnote)
                .monospacedDigit()
                .foregroundStyle(Palette.text)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Palette.glass, in: RoundedRectangle(cornerRadius: 6))
                .padding(6)
        }
    }

    private var check: some View {
        ZStack {
            Circle().fill(isPicked ? Palette.yellow : Palette.glass)
            Circle().strokeBorder(Palette.text, lineWidth: 2)
            if isPicked { PlainIcon(.check).frame(width: 16, height: 16).foregroundStyle(Palette.background) }
        }
        .frame(width: 24, height: 24)
        .padding(7)
    }
}

extension View {
    /// At the bottom of the page: what is about to be deleted, and then what
    /// was. Nothing on it moves.
    func driveVideosBar(_ host: CameraHost, _ layout: CameraLayout, isShown: Bool) -> some View {
        overlay(alignment: .bottom) {
            if isShown, let desk = host.driveVideos {
                DriveVideosBar(desk: desk)
                    .padding(.horizontal, SheetSize.side)
                    // As the page above it (`SheetBody`).
                    .padding(layout.isMirrored ? .leading : .trailing, layout.isLandscape ? 8 : 0)
                    .padding(.bottom, SheetSize.bottom(layout, insets: host.place.insets))
            }
        }
    }
}

private struct DriveVideosBar: View {
    let desk: DriveVideosDesk

    var body: some View {
        let picked = desk.picked
        ZStack {
            if desk.isSelecting {
                Button(action: desk.askForPicked) {
                    HStack(spacing: 8) {
                        PlainIcon(.trash).frame(width: 21, height: 21)
                        Text(
                            picked.isEmpty
                                ? String(localized: "Scegli i video da eliminare")
                                : DriveVideoWords.deleteButton(
                                    count: picked.count, bytes: picked.reduce(0) { $0 + ($1.bytes ?? 0) }))
                    }
                }
                .buttonStyle(CutmanButtonStyle(kind: .destructive))
                .disabled(picked.isEmpty)
                // The list goes on behind it.
                .background(Palette.sheet, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("drive.delete")
            } else if let said = desk.said {
                CameraNoticeView(notice: said) {}
            }
        }
        .transition(.opacity)
        .animation(.easeOut(duration: 0.15), value: desk.isSelecting)
        .animation(.easeOut(duration: 0.15), value: desk.said)
    }
}
