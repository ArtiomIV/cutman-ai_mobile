#if DEBUG
    import CutmanAppModel
    import CutmanProtocol
    import CutmanTransfer
    import Foundation

    /// Screen states for screenshots and UI tests, loaded with the launch
    /// argument `-cutmanFixture <name>`. Debug builds only: none of this is
    /// compiled into a Release app. Everything lives in memory (secrets,
    /// queue, preferences): a fixture never touches the Keychain, the
    /// library or the network.
    enum Fixture: String, CaseIterable {
        case notPaired
        case scanner
        case scannerRefused
        case cameraDenied
        case pairingWaiting
        case pairingAccepted
        case pairingRejected
        case pairingExpired
        case paired
        case pairedNotAssigned
        case pairedNoEvent
        case pairedUnreachable
        case pairingLost
        /// Paired, with videos in the queue: the switch «Usa la regia».
        case pairedQueue
        case longLabel
        case videos
        case videosNotice
        case videosEmpty
        case videosAutoEnded
        case transfers
        case transfersStopped
        case transfersAutomatic
        case transfersAutomaticConfirm
        case transfersLongName
        case settings
        case confirmUnpair
        case eveningMode
        case toastRefused
        case toastWorking
        case removeConfirm
        case unpairing
        case hotspotByHand
        case hotspotUnreachable
        case hotspotRescan
        // The camera (T16.18.E): CameraFixtures.swift.
        case cameraReady
        case cameraRecording
        /// «Invio automatico» off, a recording just ended.
        case cameraNotSending
        case cameraFormat
        case cameraInterrupted
        case cameraInCall
        case cameraHeat
        case cameraLowSpace
        case cameraNoRegia
        case cameraNoEvent
        /// `-cutmanSSD`: FixtureSSD.
        case cameraSSD
        case cameraFast
        case cameraPermissions
        case cameraRefused
        case cameraSettings
        case cameraNoPhotos
        // LUT, PRO, presets, aids (T16.19-T16.26).
        case cameraLUT
        case cameraCompare
        case cameraImport
        case cameraImportBad
        case cameraPRO
        case cameraPROFrozen
        /// 3200 K with one tap: the picture still split.
        case cameraKelvin
        /// Only the picture.
        case cameraClean
        case cameraCleanRecording
        case settingsLUT
        case settingsLUTDelete
        case cameraPresets
        case cameraPresetNew
        case cameraPresetUndo
        case settingsPresets
        case cameraCreate
        case cameraLUTMissing
        case cameraAids
        case cameraAidsLoud

        static func requested(_ defaults: UserDefaults = .standard) -> Fixture? {
            defaults.string(forKey: "cutmanFixture").flatMap(Fixture.init(rawValue:))
        }

        // MARK: - What each fixture is

        private enum Regia {
            case none
            case answers(Result<MeOut, MobileAPIError>)
        }

        private static let evening = EventRef(eventID: "evening-1", name: "Mestre 19/12")
        private static let connected = MeOut(
            deviceID: "D1", deviceName: "iPhone", label: "CAM2", assigned: true, event: evening)

        private var regia: Regia {
            switch self {
            case .notPaired, .scanner, .scannerRefused, .cameraDenied, .pairingWaiting, .pairingAccepted,
                .pairingRejected, .pairingExpired, .videosEmpty, .hotspotByHand, .hotspotRescan:
                .none
            case .pairedNotAssigned:
                .answers(.success(MeOut(deviceID: "D1", deviceName: "iPhone", label: nil, assigned: false, event: Self.evening)))
            case .pairedNoEvent, .cameraNoEvent:
                .answers(.success(MeOut(deviceID: "D1", deviceName: "iPhone", label: nil, assigned: false, event: nil)))
            case .pairedUnreachable, .hotspotUnreachable, .cameraNoRegia:
                .answers(.failure(.transport(.timedOut)))
            case .pairingLost:
                .answers(
                    .failure(.api(APIError(httpStatus: 401, code: .deviceRevoked, message: "revoked"))))
            case .longLabel:
                .answers(
                    .success(
                        MeOut(
                            deviceID: "D1", deviceName: "iPhone", label: "CAMERA-SUD-12", assigned: true,
                            event: EventRef(eventID: "evening-1", name: "Mestre, Palazzetto dello Sport 19/12"))))
            default:
                .answers(.success(Self.connected))
            }
        }

        private var sheet: AppSheet? {
            switch self {
            case .videosEmpty, .transfers, .transfersStopped, .transfersLongName, .transfersAutomatic,
                .transfersAutomaticConfirm, .removeConfirm: .transfers
            case .settings, .confirmUnpair, .eveningMode, .toastWorking, .unpairing: .settings
            default: isCamera ? nil : .connections
            }
        }

        var isCamera: Bool {
            (rawValue.hasPrefix("camera") && self != .cameraDenied) || rawValue.hasPrefix("settingsLUT")
                || rawValue.hasPrefix("settingsPreset")
        }

        private var pairingPhase: PairingPhase {
            switch self {
            case .pairingWaiting: .waiting(matchCode: "4821", expiresAt: Date().addingTimeInterval(102))
            case .pairingAccepted: .accepted(regiaName: "PC di regia", label: "CAM2")
            case .pairingRejected: .rejected
            case .pairingExpired: .expired
            case .hotspotByHand: .joinNetworkByHand(ssid: "Regia CutManAI")
            default: .idle
            }
        }

        private var cameraState: CameraState {
            self == .cameraDenied ? .denied : .checking
        }

        // MARK: - Building it

        @MainActor
        func makeModel(camera: (any CameraRecordings)? = nil) -> AppModel {
            let secrets = InMemorySecretStore()
            let store = TransferStore(modelContainer: try! TransferStore.makeContainer(url: nil))
            let staging = StagingArea(
                root: FileManager.default.temporaryDirectory.appendingPathComponent("fixture-staging-\(UUID().uuidString)"))
            let preferences = AppPreferences(store: InMemoryKeyValueStore())
            preferences.remember(eventID: "evening-0", name: "Mestre 18/12")
            if self == .videos || self == .videosNotice || (isCamera && !isByHand) {
                preferences.autoSend = AutoSendState(session: AutoSendSession(since: Date(), eventID: "evening-1"))
            }
            if self == .videosAutoEnded { preferences.autoSend = AutoSendState(ended: .eveningChanged) }
            if [.settings, .confirmUnpair, .toastWorking, .unpairing].contains(self) {
                Self.fillStaging(staging, bytes: 3_200_000_000)
            }
            if case .answers = regia {
                try? PairingRecordStore(store: secrets).save(
                    PairingRecord(
                        deviceID: "D1", hosts: ["192.168.1.20", "10.42.0.1"], port: 8711,
                        spkiPin: String(repeating: "A", count: 43), regiaName: "PC di regia", pairedAt: Date()))
            }
            if self == .hotspotUnreachable {
                try? HotspotCredentialStore(store: secrets).save(
                    HotspotNetwork(ssid: "Regia CutManAI", passphrase: Secret("esempio-password")),
                    pin: String(repeating: "A", count: 43))
            }
            let regia = self.regia
            var dependencies = AppDependencies(
                secrets: secrets, store: store, staging: staging, videos: FixtureVideos(), preferences: preferences,
                makePairingService: { throw PairingFailure.keyUnavailable },
                makeRuntime: { _ in
                    guard case .answers(let result) = regia else { throw AppDependencies.RuntimeError.noAddress }
                    return PairedRuntime(
                        regia: FixtureRegia(result: result), engine: FixtureEngine(store: store, staging: staging))
                })
            if let camera { dependencies.camera = camera }
            // `-cutmanRegiaOff YES`: any fixture, with «Usa la regia» off.
            if UserDefaults.standard.bool(forKey: "cutmanRegiaOff") { preferences.usesRegia = false }
            let model = AppModel(dependencies: dependencies, sheet: sheet, pairingPhase: pairingPhase, cameraState: cameraState)
            switch self {
            case .scanner: model.openScanner()
            case .cameraDenied:
                model.openScanner()
                model.cameraState = .denied
            case .scannerRefused:
                model.openScanner()
                model.scannerMessage = QRScan.notCutman
            case .videosNotice: model.libraryNotice = .onlyTheApp
            case .toastRefused: model.libraryNotice = .denied
            case .eveningMode: model.isEveningMode = true
            case .hotspotRescan:
                model.openScanner()
                model.scannerMessage = PairingFlow.rescanOnNetworkMessage
            default: break
            }
            let fixture = self
            Task { @MainActor in
                try? await fixture.seed(FixtureSeeder(store: store))
                await model.reloadItems()
                // The message of an action, as the action leaves it.
                if fixture == .toastRefused {
                    model.toast.show(
                        String(localized: "Serve l'accesso alla galleria: vedi la spiegazione qui sotto."), .refused)
                }
                if fixture == .toastWorking { model.toast.show(String(localized: "Scollego il telefono…"), .working) }
                if fixture == .confirmUnpair {
                    // After the screen is laid out: the dialog anchors to its button.
                    try? await Task.sleep(for: .milliseconds(800))
                    model.isConfirmingUnpair = true
                }
                if fixture == .removeConfirm,
                    let sending = model.items.first(where: { $0.uploadID != nil && $0.state == .sending })
                {
                    try? await Task.sleep(for: .milliseconds(800))
                    await model.requestRemove(sending.id)
                }
                if fixture == .transfersAutomaticConfirm {
                    try? await Task.sleep(for: .milliseconds(800))
                    model.askToRemoveAutomatic()
                }
                if fixture == .unpairing {
                    await model.start(loop: false)
                    try? await Task.sleep(for: .milliseconds(800))
                    Task { await model.unpair() }
                }
            }
            return model
        }

        /// The queue of each fixture, oldest first (the screens show the
        /// newest first).
        private func seed(_ seeds: FixtureSeeder) async throws {
            switch self {
            case .videos, .eveningMode, .videosNotice, .videosAutoEnded, .toastRefused:
                _ = try await seeds.delivered("IMG_0405.MOV", size: 820_000_000)
                _ = try await seeds.queued("IMG_0406.MOV", size: 410_000_000)
                _ = try await seeds.queued("IMG_0407.MOV", size: 1_200_000_000)
                _ = try await seeds.sending("IMG_0408.MOV", size: 1_800_000_000, fraction: 0.64)
                _ = try await seeds.delivered("IMG_0409.MOV", size: 950_000_000)
                _ = try await seeds.delivered("IMG_0410.MOV", size: 1_100_000_000)
            case .transfers, .pairedQueue:
                _ = try await seeds.delivered("IMG_0410.MOV", size: 1_100_000_000)
                _ = try await seeds.verifying("IMG_0411.MOV", size: 640_000_000)
                _ = try await seeds.queued("IMG_0413.MOV", size: 420_000_000)
                _ = try await seeds.sending("IMG_0412.MOV", size: 1_800_000_000, fraction: 0.64)
            case .transfersStopped:
                _ = try await seeds.stopped(.eventChanged, name: "IMG_0399.MOV", size: 900_000_000, eventID: "evening-0")
                _ = try await seeds.stopped(.regiaDiskFull, name: "IMG_0415.MOV", size: 3_000_000_000, eventID: "evening-1")
                _ = try await seeds.stopped(.notAssigned, name: "IMG_0414.MOV", size: 2_400_000_000)
            case .transfersAutomatic, .transfersAutomaticConfirm:
                _ = try await seeds.delivered("IMG_0410.MOV", size: 1_100_000_000)
                _ = try await seeds.sending("CUT_20261219_211402.MOV", size: 900_000_000, fraction: 0.4)
                _ = try await seeds.queued("IMG_0413.MOV", size: 420_000_000)
                for name in ["IMG_0420.MOV", "IMG_0421.MOV", "IMG_0422.MOV"] {
                    _ = try await seeds.toPrepare(name, size: 300_000_000, automatic: true)
                }
            case .transfersLongName:
                _ = try await seeds.stopped(
                    .originalInICloud, name: "Riprese ingresso pugile angolo rosso, seconda camera.MOV",
                    size: 2_400_000_000)
                _ = try await seeds.stopped(.formatNotAllowed, name: "IMG_0420.HEIC", size: 4_000_000)
                _ = try await seeds.sending(
                    "Finale_Campionato_Italiano_Superleggeri_Round12_KO.MOV", size: 12_400_000_000, fraction: 0.31)
            case .removeConfirm:
                _ = try await seeds.delivered("IMG_0410.MOV", size: 1_100_000_000)
                _ = try await seeds.queued("IMG_0413.MOV", size: 420_000_000)
                _ = try await seeds.sending("IMG_0412.MOV", size: 1_800_000_000, fraction: 0.64)
            case .cameraNoRegia, .cameraNoEvent:
                for name in ["CUT_20261219_211402.MOV", "CUT_20261219_212210.MOV", "CUT_20261219_213355.MOV"] {
                    _ = try await seeds.queued(name, size: 900_000_000)
                }
            case .cameraReady, .cameraRecording, .cameraFormat, .cameraInterrupted, .cameraInCall, .cameraHeat, .cameraLowSpace,
                .cameraFast:
                _ = try await seeds.sending("CUT_20261219_211402.MOV", size: 900_000_000, fraction: 0.4)
            case .settings, .confirmUnpair, .toastWorking, .unpairing:
                _ = try await seeds.queued("IMG_0413.MOV", size: 420_000_000)
                _ = try await seeds.sending("IMG_0412.MOV", size: 1_800_000_000, fraction: 0.64)
            default:
                break
            }
        }

        /// A sparse file, so «Copie temporanee» shows a real number.
        private static func fillStaging(_ staging: StagingArea, bytes: Int64) {
            let folder = staging.directory(for: UUID())
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(StagingArea.partFileName(0))
            FileManager.default.createFile(atPath: file.path, contents: nil)
            if let handle = try? FileHandle(forWritingTo: file) {
                try? handle.truncate(atOffset: UInt64(bytes))
                try? handle.close()
            }
        }
    }

    /// Queue items in a given state, through the store's state machine.
    private struct FixtureSeeder {
        let store: TransferStore
        static let partSize: Int64 = 64 * 1024 * 1024

        func toPrepare(_ name: String, size: Int64, automatic: Bool = false) async throws -> TransferItem {
            try await store.enqueue(
                NewTransfer(
                    recordingID: "pk1-" + UUID().uuidString, assetID: "fixture-" + UUID().uuidString,
                    originalName: name, creationDate: Date(), expectedSize: size, automatic: automatic),
                partSize: Self.partSize)
        }

        func queued(_ name: String, size: Int64) async throws -> TransferItem {
            let item = try await toPrepare(name, size: size)
            _ = try await store.update(item.id, event: .startPreparation)
            let plan = try PartPlan(fileSize: size, partSize: Self.partSize)
            var patch = TransferPatch()
            patch.size = size
            patch.sha256 = String(repeating: "a", count: 64)
            patch.partHashes = Array(repeating: String(repeating: "b", count: 64), count: plan.partCount)
            return try await store.update(item.id, event: .prepared, patch)
        }

        func sending(_ name: String, size: Int64, fraction: Double, eventID: String = "evening-1") async throws
            -> TransferItem
        {
            let plan = try PartPlan(fileSize: size, partSize: Self.partSize)
            return try await sending(name, size: size, confirmed: Int(Double(plan.partCount) * fraction), eventID: eventID)
        }

        func sending(_ name: String, size: Int64, confirmed: Int, eventID: String) async throws -> TransferItem {
            let item = try await queued(name, size: size)
            var patch = TransferPatch()
            patch.uploadID = "U" + String(UUID().uuidString.prefix(21))
            patch.eventID = eventID
            patch.confirmedParts = Array(0..<confirmed)
            return try await store.update(item.id, event: .uploadOpened, patch)
        }

        func verifying(_ name: String, size: Int64) async throws -> TransferItem {
            let plan = try PartPlan(fileSize: size, partSize: Self.partSize)
            return try await sending(name, size: size, confirmed: plan.partCount, eventID: "evening-1")
        }

        func delivered(_ name: String, size: Int64) async throws -> TransferItem {
            let item = try await sending(name, size: size, confirmed: 1, eventID: "evening-1")
            return try await store.update(item.id, event: .delivered, TransferPatch())
        }

        func stopped(_ reason: StopReason, name: String, size: Int64, eventID: String? = nil) async throws
            -> TransferItem
        {
            let item = try await queued(name, size: size)
            var patch = TransferPatch()
            if let eventID {
                patch.uploadID = "U" + String(UUID().uuidString.prefix(21))
                patch.eventID = eventID
            }
            return try await store.update(item.id, event: .stop(reason), patch)
        }
    }

    /// The regia's `/me`, fixed. A cancel and `DELETE /me` never answer
    /// (the «Scollega» fixture shows the phone already unpaired, telling
    /// the regia).
    private struct FixtureRegia: RegiaStatusSource {
        let result: Result<MeOut, MobileAPIError>

        func me() async throws(MobileAPIError) -> MeOut {
            try result.get()
        }

        func cancelUpload(uploadID: String) async throws(MobileAPIError) -> UploadCancelled {
            try? await Task.sleep(for: .seconds(3600))
            throw .transport(.cancelled)
        }

        func unpair() async throws(MobileAPIError) -> Unpaired {
            try? await Task.sleep(for: .seconds(3600))
            throw .transport(.cancelled)
        }

        func close() async {}
        func detachStore() async {}
    }

    /// A queue that never moves by itself: the screen stays as seeded.
    private struct FixtureEngine: QueueEngine {
        let store: TransferStore
        let staging: StagingArea

        func start() async {}
        func foreground() async {}
        func runOnce(source: any VideoSource) async {}
        func retryWaiting() async {}
        func catchUpSending(within limit: Duration) async {}
        func followIdleSending() async {}
        func shutdown() async {}

        func enqueue(_ new: NewTransfer) async throws -> TransferItem {
            try await OfflineEngine(store: store, staging: staging).enqueue(new)
        }

        func retry(_ id: UUID) async throws -> TransferItem {
            try await current(id)
        }

        func resendHere(_ id: UUID) async throws -> TransferItem {
            try await current(id)
        }

        func cancel(_ id: UUID) async throws -> CancelOutcome {
            try await OfflineEngine(store: store, staging: staging).cancel(id)
        }

        func cancelOnPhone(_ id: UUID) async throws -> CancelOutcome {
            try await cancel(id)
        }

        private func current(_ id: UUID) async throws -> TransferItem {
            guard let item = try await store.item(id) else { throw QueueActionError.notPaired }
            return item
        }
    }

    /// A library with full access and no videos.
    private struct FixtureVideos: VideoSource {
        func access() -> LibraryAccess { .full }
        func requestAccess() async -> LibraryAccess { .full }
        func transfer(forLocalIdentifier id: String, automatic: Bool) -> NewTransfer? { nil }
        func chunkSource(for item: TransferItem) -> (any ChunkSource)? { nil }
        func newRecordings(since: Date) -> AsyncStream<NewTransfer> { AsyncStream { $0.finish() } }
        func recordings(since: Date) -> [NewTransfer] { [] }
    }
#endif
