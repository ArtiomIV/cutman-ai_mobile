#if DEBUG
    import AVFoundation
    import CutmanCamera
    import Foundation

    /// «Video sul supporto» (`-cutmanFixture cameraSSD -cutmanDriveVideos list`):
    /// real files, as heavy as they say and with nothing in them.
    enum DriveVideosFixture: String {
        /// The eight of S15; three chosen (S17); the question; the one with the
        /// longest name playing (S16).
        case list, select, ask, watch
        /// The drive goes while it plays.
        case unplugged
        /// One deleted from a computer, one changed, one still being written.
        case old
        /// Three to delete, and one is not there any more.
        case partial
        case empty
        /// «File», with its row (S4).
        case file

        static let requested =
            UserDefaults.standard.string(forKey: "cutmanDriveVideos").flatMap(DriveVideosFixture.init(rawValue:))

        struct Video {
            var hour: Int
            var minute: Int
            var seconds: Double
            var format: FileFormat
            var bytes: UInt64
            var light = FixtureLook.Light(gain: 1, kelvin: 5000)
            /// Recorded with the phone upright.
            var isUpright = false
        }

        private static let hdr = FileFormat(.hevc, .hdr, megabits: 60)

        static let evening: [Video] = [
            Video(hour: 21, minute: 14, seconds: 192, format: .logProRes, bytes: 17_000_000_000, isUpright: true),
            Video(hour: 21, minute: 2, seconds: 168, format: .logProRes, bytes: 14_800_000_000, light: .init(gain: 0.7, kelvin: 5000)),
            Video(hour: 20, minute: 51, seconds: 245, format: hdr, bytes: 2_300_000_000, light: .init(gain: 1.1, kelvin: 6500)),
            Video(hour: 20, minute: 33, seconds: 80, format: .log, bytes: 700_000_000, light: .init(gain: 0.8, kelvin: 4000)),
            Video(hour: 20, minute: 18, seconds: 220, format: FileFormat(.proRes(.proxy), .log), bytes: 19_400_000_000, light: .init(gain: 0.9, kelvin: 7000)),
            Video(hour: 20, minute: 5, seconds: 46, format: FileFormat(.h264, .rec709, megabits: 30), bytes: 400_000_000, light: .init(gain: 0.6, kelvin: 4500)),
            Video(hour: 19, minute: 52, seconds: 130, format: hdr, bytes: 1_200_000_000),
            Video(hour: 19, minute: 40, seconds: 65, format: .standard, bytes: 500_000_000, light: .init(gain: 1.2, kelvin: 5500)),
        ]

        /// On the drive and in the store, as the takes of an evening leave them.
        /// - Returns: them, in the same order.
        @discardableResult
        static func fill(_ store: RecordingStore, _ drive: FixtureDrive, _ videos: [Video] = evening) async throws -> [UUID] {
            var ids: [UUID] = []
            for (index, video) in videos.enumerated() {
                let start =
                    Calendar.current.date(bySettingHour: video.hour, minute: video.minute, second: 0, of: Date()) ?? Date()
                let name = "IMG_0\(200 - index).MOV"
                let url = drive.folder.appendingPathComponent(name)
                try await write(video, to: url)
                try FileManager.default.setAttributes([.creationDate: start], ofItemAtPath: url.path)
                let take = UUID()
                let item = try store.begin(
                    at: start, galleryCopy: false,
                    kind: RecordingKind(
                        format: video.format, isForRegia: false, take: take,
                        drive: DriveFile(driveName: FixtureDrive.ssd.name, fileName: name)))
                store.pretend(item.id, isAt: ScopedFile(own: url))
                try store.finish(item.id)
                ids.append(item.id)
            }
            // Somebody else's.
            try Data([1, 2, 3]).write(to: drive.folder.appendingPathComponent("vacanze.MOV"))
            return ids
        }

        /// The first and the last picture, then an empty part as big as it takes.
        private static func write(_ video: Video, to url: URL) async throws {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            let input = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 384, AVVideoHeightKey: 216])
            if video.isUpright { input.transform = CGAffineTransform(rotationAngle: .pi / 2) }
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
            writer.add(input)
            guard writer.startWriting(), let frame = FixtureScene.sensorFrame(rotation: video.isUpright ? 90 : 0, light: video.light)
            else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            writer.startSession(atSourceTime: .zero)
            for time in [0, video.seconds - 0.1] {
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
                adaptor.append(frame, withPresentationTime: CMTime(seconds: time, preferredTimescale: 600))
            }
            input.markAsFinished()
            // Or the last picture lasts as long as the one before it.
            writer.endSession(atSourceTime: CMTime(seconds: video.seconds, preferredTimescale: 600))
            await writer.finishWriting()
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            let size = try file.seekToEnd()
            guard video.bytes > size + 16 else { return }
            var atom = Data([0, 0, 0, 1]) + Data("free".utf8)
            withUnsafeBytes(of: (video.bytes - size).bigEndian) { atom.append(contentsOf: $0) }
            try file.write(contentsOf: atom)
            // Takes no room on the disk.
            try file.truncate(atOffset: video.bytes)
        }

        @MainActor
        func play(_ host: CameraHost) async {
            guard let store = host.parts.store, let drive = host.parts.drives as? FixtureDrive, let desk = host.driveVideos
            else { return }
            let ids = self == .empty ? [] : (try? await Self.fill(store, drive)) ?? []
            func remove(_ index: Int) {
                guard let name = store.recording(ids[index])?.kind.drive?.fileName else { return }
                try? FileManager.default.removeItem(at: drive.folder.appendingPathComponent(name))
                if self == .old, index == 2 { try? Data([1]).write(to: drive.folder.appendingPathComponent(name)) }
            }
            if self == .old {
                remove(1)
                remove(2)
                let name = "IMG_0201.MOV", url = drive.folder.appendingPathComponent(name)
                try? Data([1]).write(to: url)
                let start = Calendar.current.date(bySettingHour: 21, minute: 20, second: 0, of: Date()) ?? Date()
                try? FileManager.default.setAttributes([.creationDate: start], ofItemAtPath: url.path)
                let kind = RecordingKind(isForRegia: false, drive: DriveFile(driveName: FixtureDrive.ssd.name, fileName: name))
                if let item = try? store.begin(at: start, galleryCopy: false, kind: kind) {
                    store.pretend(item.id, isAt: ScopedFile(own: url))
                }
            }
            if self == .ask, let take = store.recording(ids[0])?.kind.take,
                let standard = try? store.begin(at: Date(), galleryCopy: false, kind: RecordingKind(take: take))
            {
                try? Data([1]).write(to: store.movieURL(standard.id))
                try? store.finish(standard.id)
            }
            host.settingsPage = self == .file ? .file : .driveVideos
            host.model.sheet = .settings
            for _ in 0..<100 where desk.shelf.videos == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard let videos = desk.shelf.videos else { return }
            switch self {
            case .list, .old, .empty, .file: break
            case .select, .ask, .partial:
                desk.select(true)
                for index in [0, 1, 4] { desk.tap(videos[index]) }
                if self != .select { desk.askForPicked() }
                if self == .partial {
                    remove(1)
                    desk.confirm()
                }
            case .watch, .unplugged:
                desk.tap(videos[2])
                for _ in 0..<100 where desk.watching?.state != .ready { try? await Task.sleep(for: .milliseconds(100)) }
                desk.watching?.seek(to: 96)
                if self == .unplugged {
                    try? await Task.sleep(for: .seconds(1))
                    drive.plug(false)
                }
            }
        }
    }
#endif
