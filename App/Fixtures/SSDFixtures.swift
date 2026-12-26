#if DEBUG
    import CutmanCamera
    import Foundation

    extension Fixture {
        /// «Invio automatico» off from the start.
        var isByHand: Bool {
            self == .cameraNotSending
                || self == .cameraSSD && [.byHand, .missingByHand].contains(FixtureSSD.requested)
        }
    }

    /// What the drive of `cameraSSD` does (`-cutmanSSD unplugged`).
    enum FixtureSSD: String {
        /// Connected, before recording.
        case ready
        case absent, missing, full, many
        case notAsked, refused
        /// Of a format iOS only reads.
        case notWritable
        /// Not enough for the ProRes chosen.
        case slow
        case opening, notOpening, recording, unplugged
        /// After the stop.
        case writing, lost
        /// The same as `writing`, under «Crea LUT» and on the card of a cut take.
        case writingCreate, writingCut
        /// «Invio automatico» off, the drive there or not.
        case byHand, missingByHand

        static let requested =
            UserDefaults.standard.string(forKey: "cutmanSSD").flatMap(FixtureSSD.init(rawValue:)) ?? .ready

        /// Another quality from the start (`-cutmanQuality custom`: in HDR).
        private static let quality =
            UserDefaults.standard.string(forKey: "cutmanQuality").flatMap(SaveFormat.init(rawValue:))

        /// How long a message stays: what lasts comes after it.
        var messageSeconds: Double { [.writing, .writingCreate, .writingCut, .opening].contains(self) ? 1 : 60 }

        func makeDrive() -> FixtureDrive? {
            var full = FixtureDrive.ssd
            full.freeBytes = 1_000_000_000
            return switch self {
            case .absent: try? FixtureDrive([])
            case .missing, .missingByHand: try? FixtureDrive(isHere: false)
            case .full: try? FixtureDrive([full])
            case .many:
                try? FixtureDrive([
                    ExternalDrive(id: "USB", name: "USB DISK 32 GB", freeBytes: 28_000_000_000, isRecommended: false),
                    ExternalDrive(id: "K", name: "KINGSTON 64 GB", freeBytes: 1_000_000_000, isRecommended: true),
                    FixtureDrive.ssd,
                ])
            case .notAsked: try? FixtureDrive(access: .notAsked)
            case .refused: try? FixtureDrive(access: .denied)
            default: try? FixtureDrive()
            }
        }

        /// - Parameter record: «Registra», some time ago.
        @MainActor
        func play(_ host: CameraHost, record: () async -> Void) async {
            guard let controller = host.controller, let drive = host.parts.drives as? FixtureDrive else { return }
            drive.isReadOnly = self == .notWritable
            let storage = controller.storage
            for _ in 0..<50 where storage.drives != drive.drives { try? await Task.sleep(for: .milliseconds(100)) }
            for one in storage.drives where self != .notWritable {
                storage.pretend(DriveSpeed(bytesPerSecond: self == .slow ? 60e6 : 900e6), of: one.id)
            }
            if let quality = Self.quality {
                await host.change {
                    $0.saveFormat = quality
                    $0.custom.colour = .hdr
                }
            }
            if self == .absent { return }
            host.save(to: self == .many ? .drive(id: "USB", name: "USB DISK 32 GB") : FixtureDrive.target)
            if Self.quality == nil { await host.change { $0.saveFormat = self == .slow ? .logProRes : .log } }
            let camera = host.driver as? FixtureCamera
            switch self {
            case .recording: await record()
            case .unplugged:
                await record()
                camera?.write(until: 80)
                // The file is safe on the drive every ten seconds.
                try? await Task.sleep(for: .seconds(12))
                drive.plug(false)
            case .opening:
                await host.model.setUsesRegia(false)
                drive.hang(at: .opening)
                Task { await host.record() }
            case .notOpening:
                await host.model.setUsesRegia(false)
                drive.isBroken = true
                await host.record()
            case .writing, .writingCreate:
                await record()
                drive.hang(at: .closing)
                await host.toggleRecording()
                if self == .writingCreate { host.createLUT() }
            case .writingCut:
                await record()
                drive.hang(at: .closing)
                camera?.happen(.interrupted(.phoneCall))
            case .lost:
                await record()
                await host.toggleRecording()
                for _ in 0..<100 where storage.closingNotice != nil { try? await Task.sleep(for: .milliseconds(100)) }
                storage.pretend(lost: 12)
                // At once, without the seconds of «Video salvato».
                if let notice = storage.takeNotice { host.show(CameraWords.storage(notice)) }
            default: break
            }
        }
    }
#endif
