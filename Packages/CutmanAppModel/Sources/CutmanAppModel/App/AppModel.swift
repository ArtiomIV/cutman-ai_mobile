import CutmanProtocol
import CutmanTransfer
import Foundation
import Observation

/// Everything the four screens show and do. The views only read it and call
/// it; every rule (what a state says, when the queue runs, what «Scollega»
/// deletes) is here, testable without a device.
@MainActor
@Observable
public final class AppModel {
    // MARK: Screens
    public var selectedTab: AppTab
    public private(set) var record: PairingRecord?
    public private(set) var connection: ConnectionStatus
    /// The queue, newest first, without cancelled items.
    public private(set) var items: [TransferItem] = []
    public private(set) var eventNames: [String: String]
    public let pairing: PairingFlow
    public let toast: ToastCenter

    // Scanner (N4, second phone).
    public var isScannerOpen = false
    /// «Questo non è un QR di CutManAI», and the other refusals.
    public var scannerMessage: String?
    public var cameraState: CameraState

    // Video (N5, first phone).
    public private(set) var autoSendSince: Date?
    public var libraryNotice: LibraryNotice?

    // Impostazioni (N6).
    public var isEveningMode = false
    public private(set) var stagingBytes: Int64 = 0
    public var isConfirmingUnpair = false

    /// Rows with an action running (their buttons wait).
    public private(set) var busy: Set<UUID> = []

    // MARK: Plumbing
    @ObservationIgnored private let deps: AppDependencies
    @ObservationIgnored private var runtime: PairedRuntime?
    @ObservationIgnored private let offline: OfflineEngine
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var debouncer = ScanDebouncer()
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var started = false

    private var records: PairingRecordStore { PairingRecordStore(store: deps.secrets) }
    private var engine: any QueueEngine { runtime?.engine ?? (offline as any QueueEngine) }

    /// - Parameters:
    ///   - tab: the first tab; by default «Connessione» until paired (N4),
    ///     then «Video».
    public init(
        dependencies: AppDependencies, tab: AppTab? = nil, pairingPhase: PairingPhase = .idle,
        cameraState: CameraState = .checking
    ) {
        deps = dependencies
        offline = OfflineEngine(store: dependencies.store, staging: dependencies.staging)
        let saved = PairingRecordStore(store: dependencies.secrets).load()
        record = saved
        connection = saved == nil ? .notPaired : .checking
        selectedTab = tab ?? (saved == nil ? .connection : .videos)
        eventNames = dependencies.preferences.eventNames
        autoSendSince = dependencies.preferences.autoSendSince
        toast = ToastCenter()
        self.cameraState = cameraState
        pairing = PairingFlow(
            service: LazyPairingService(make: dependencies.makePairingService), phase: pairingPhase,
            now: dependencies.now)
        pairing.onAccepted = { [weak self] record in
            await self?.paired(record)
        }
    }

    // MARK: - Life cycle

    /// At launch: the session of the saved pairing, the queue resumed, then
    /// a loop while the app is in the foreground. `loop: false` for tests.
    public func start(loop: Bool = true) async {
        guard !started else { return }
        started = true
        if let record {
            await openRuntime(record)
        }
        if autoSendSince != nil {
            startWatching()
        }
        await refresh()
        if loop {
            self.loop = Task { [weak self] in
                await self?.runLoop()
            }
        }
    }

    /// The scene became active or went to the background.
    public func setActive(_ active: Bool) {
        let wasActive = isActive
        isActive = active
        if active && !wasActive {
            Task {
                await engine.foreground()
                await refresh()
            }
        }
    }

    /// One look at everything: the queue, the space, the regia.
    public func refresh() async {
        await reloadItems()
        await checkRegia()
        let staging = deps.staging
        stagingBytes = await Task.detached { staging.bytesUsed() }.value
    }

    private func runLoop() async {
        var tick = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard isActive else { continue }
            tick += 1
            await reloadItems()
            if tick % 3 == 0, runtime != nil {
                await engine.runOnce(source: deps.videos)
            }
            if tick % 5 == 0 {
                await checkRegia()
                let staging = deps.staging
                stagingBytes = await Task.detached { staging.bytesUsed() }.value
            }
            if tick % 10 == 0, runtime != nil {
                await engine.retryWaiting()
            }
        }
    }

    public func reloadItems() async {
        let all = (try? await deps.store.items()) ?? []
        items = all.filter { $0.state != .cancelled }.sorted { $0.createdAt > $1.createdAt }
    }

    /// `GET /me`: the connection status; it is also what makes the phone
    /// appear on the regia as «chiede di partecipare».
    private func checkRegia() async {
        guard let runtime else {
            if record == nil { connection = .notPaired }
            return
        }
        let result: Result<MeOut, MobileAPIError>
        do {
            result = .success(try await runtime.regia.me())
        } catch {
            result = .failure(error)
        }
        if case .success(let me) = result, let event = me.event {
            deps.preferences.remember(eventID: event.eventID, name: event.name)
            eventNames = deps.preferences.eventNames
        }
        // A pairing replaced while asking: its answer is old.
        guard self.runtime != nil, record != nil else { return }
        connection = ConnectionStatus(me: result)
    }

    private func openRuntime(_ record: PairingRecord) async {
        do {
            let runtime = try deps.makeRuntime(record)
            self.runtime = runtime
            await runtime.engine.start()
        } catch {
            runtime = nil
            connection = .pairingLost
            toast.show("Il collegamento salvato non si può usare: inquadra di nuovo il QR della regia.", .refused)
        }
    }

    // MARK: - Connessione

    public func openScanner() {
        scannerMessage = nil
        debouncer = ScanDebouncer()
        isScannerOpen = true
    }

    public func closeScanner() {
        isScannerOpen = false
        scannerMessage = nil
    }

    /// A QR the camera read. Only a CutManAI pairing QR closes the scanner
    /// and starts pairing; anything else says why and keeps scanning.
    public func scanned(_ payload: String) {
        guard debouncer.shouldHandle(payload, at: deps.now()) else { return }
        switch QRScan.evaluate(payload) {
        case .refused(let message):
            scannerMessage = message
        case .invite(let invite):
            isScannerOpen = false
            scannerMessage = nil
            selectedTab = .connection
            pairing.begin(invite)
        }
    }

    public func cancelPairing() {
        pairing.cancel()
        toast.show("Collegamento annullato.", .done)
    }

    /// The regia accepted: the record replaces the old one (kept until now,
    /// so «Inquadra un altro QR» never leaves the phone without a regia).
    private func paired(_ new: PairingRecord) async {
        let old = record
        if let old, !old.isSameRegistration(as: new) {
            // Another regia, or another identity on it: its upload tokens mean nothing here.
            let vault = UploadTokenVault(store: deps.secrets)
            for uploadID in vault.storedUploadIDs() { vault.remove(for: uploadID) }
        }
        await runtime?.forgetSession()
        try? deps.secrets.delete(SessionClient.tokenStorageKey)
        do {
            try records.save(new)
        } catch {
            toast.show("Il telefono non ha potuto salvare il collegamento: riprova.", .refused)
            return
        }
        record = new
        connection = .checking
        await openRuntime(new)
        // Videos stopped because the pairing was lost go again by themselves.
        for item in items where item.state == .stopped
            && (item.stopReason == .pairingLost || item.stopReason == .serverIdentityChanged)
        {
            _ = try? await engine.retry(item.id)
        }
        toast.show("Collegato a \(new.regiaName).", .done)
        await refresh()
    }

    // MARK: - Impostazioni

    /// «Scollega questo telefono» (after the confirmation): the uploads in
    /// flight are cancelled on the regia, then the phone forgets everything
    /// of the pairing: upload tokens, session, device key, the record. The
    /// regia keeps listing the phone until its operator removes it (there is
    /// no route for a phone to leave).
    public func unpair() async {
        isConfirmingUnpair = false
        guard record != nil else { return }
        toast.show("Scollego il telefono…", .working)
        stopWatchingUntilRepaired()
        for item in items where !item.state.isFinal {
            _ = try? await engine.cancel(item.id)
            try? await deps.store.remove(item.id)
        }
        let vault = UploadTokenVault(store: deps.secrets)
        for uploadID in vault.storedUploadIDs() { vault.remove(for: uploadID) }
        await runtime?.forgetSession()
        try? deps.secrets.delete(SessionClient.tokenStorageKey)
        try? DeviceKeyStore.delete(from: deps.secrets)
        try? records.delete()
        runtime = nil
        record = nil
        connection = .notPaired
        pairing.cancel()
        selectedTab = .connection
        if autoSendSince != nil { startWatching() }
        await reloadItems()
        toast.show("Telefono scollegato. In regia resta nell'elenco finché non lo tolgono.", .done)
    }

    private func stopWatchingUntilRepaired() {
        watch?.cancel()
        watch = nil
    }

    /// How many videos «Scollega» would cancel.
    public var liveItemCount: Int {
        items.filter { !$0.state.isFinal }.count
    }

    // MARK: - Video

    /// Before the picker opens: asks for the library once; refuses with the
    /// reason when there is no access.
    public func prepareToPick() async -> Bool {
        var access = deps.videos.access()
        if access == .notDetermined {
            access = await deps.videos.requestAccess()
        }
        switch access {
        case .full, .limited:
            if libraryNotice == .denied { libraryNotice = nil }
            return true
        case .denied, .notDetermined:
            libraryNotice = .denied
            toast.show("Serve l'accesso alla galleria: vedi la spiegazione qui sotto.", .refused)
            return false
        }
    }

    /// The videos picked by hand go into the queue.
    public func addPicked(_ identifiers: [String]) async {
        guard !identifiers.isEmpty else { return }
        var added = 0
        var already = 0
        var refused = 0
        var unreadable = 0
        for id in identifiers {
            guard let new = deps.videos.transfer(forLocalIdentifier: id, automatic: false) else {
                unreadable += 1
                continue
            }
            var dismissed = deps.preferences.dismissedRecordings
            if dismissed.remove(new.recordingID) != nil { deps.preferences.dismissedRecordings = dismissed }
            let known = items.contains { $0.recordingID == new.recordingID }
            do {
                let item = try await engine.enqueue(new)
                if known {
                    already += 1
                } else if item.state == .stopped {
                    refused += 1
                } else {
                    added += 1
                }
            } catch {
                unreadable += 1
            }
        }
        await reloadItems()
        // With limited access the picker lists every video, but the app can
        // read only those the videomaker allowed: say so, not «unreadable».
        let outsideSelection = unreadable > 0 && deps.videos.access() == .limited
        if outsideSelection {
            libraryNotice = .outsideSelection
        } else if libraryNotice == .outsideSelection {
            libraryNotice = nil
        }
        toast.show(
            Self.pickSummary(
                added: added, already: already, refused: refused, unreadable: unreadable, paired: record != nil,
                outsideSelection: outsideSelection),
            added > 0 || already > 0 ? .done : .refused)
    }

    /// The toast after picking: `2 video in coda · 1 non si può leggere`.
    static func pickSummary(
        added: Int, already: Int, refused: Int, unreadable: Int, paired: Bool, outsideSelection: Bool = false
    ) -> String {
        var parts: [String] = []
        if added > 0 {
            let queued = added == 1 ? "1 video in coda" : "\(added) video in coda"
            parts.append(paired ? queued : queued + ": partono dopo il collegamento")
        }
        if already > 0 { parts.append(already == 1 ? "1 era già in lista" : "\(already) erano già in lista") }
        if refused > 0 {
            parts.append(refused == 1 ? "1 non accettato: vedi Trasferimenti" : "\(refused) non accettati: vedi Trasferimenti")
        }
        if unreadable > 0 && outsideSelection {
            parts.append(
                unreadable == 1
                    ? "1 non è tra i video consentiti all'app: vedi Video"
                    : "\(unreadable) non sono tra i video consentiti all'app: vedi Video")
        } else if unreadable > 0 {
            parts.append(unreadable == 1 ? "1 non si può leggere" : "\(unreadable) non si possono leggere")
        }
        return parts.isEmpty ? "Nessun video aggiunto." : parts.joined(separator: " · ")
    }

    /// «Invio automatico»: on only with full library access.
    public func setAutoSend(_ on: Bool) async {
        guard on else {
            deps.preferences.autoSendSince = nil
            autoSendSince = nil
            stopWatchingUntilRepaired()
            toast.show("Invio automatico spento.", .done)
            return
        }
        var access = deps.videos.access()
        if access == .notDetermined {
            access = await deps.videos.requestAccess()
        }
        guard access == .full else {
            libraryNotice = access == .limited ? .needsFullAccess : .denied
            toast.show("Invio automatico non acceso: manca l'accesso completo alla galleria.", .refused)
            return
        }
        libraryNotice = nil
        let since = deps.now()
        deps.preferences.autoSendSince = since
        autoSendSince = since
        startWatching()
        toast.show("Invio automatico acceso: partono solo i video registrati da adesso.", .done)
    }

    private func startWatching() {
        watch?.cancel()
        guard let since = autoSendSince else { return }
        let stream = deps.videos.newRecordings(since: since)
        watch = Task { [weak self] in
            for await new in stream {
                guard let self, !Task.isCancelled else { return }
                await self.autoEnqueue(new)
            }
        }
    }

    private func autoEnqueue(_ new: NewTransfer) async {
        guard !deps.preferences.dismissedRecordings.contains(new.recordingID) else { return }
        guard !items.contains(where: { $0.recordingID == new.recordingID }) else { return }
        do {
            _ = try await engine.enqueue(new)
            toast.show("Nuovo video in coda: \(new.originalName)", .done)
        } catch {
            toast.show("Nuovo video non messo in coda: \(new.originalName)", .refused)
        }
        await reloadItems()
    }

    // MARK: - Trasferimenti

    public func perform(_ action: TransferAction, on id: UUID) async {
        guard !busy.contains(id), let item = items.first(where: { $0.id == id }) else { return }
        busy.insert(id)
        defer { busy.remove(id) }
        switch action {
        case .retry, .resendHere:
            guard runtime != nil else {
                toast.show("Collega prima il telefono alla regia, nella scheda Connessione.", .refused)
                return
            }
            toast.show(action == .retry ? "Riprovo…" : "Lo mando nella serata aperta…", .working)
            do {
                let next: TransferItem
                if action == .retry {
                    next = try await engine.retry(id)
                } else {
                    next = try await engine.resendHere(id)
                }
                if next.state == .stopped {
                    toast.show(TransferPresenter.row(next, eventNames: eventNames).statusText, .refused)
                } else {
                    let done = action == .retry ? "Di nuovo in invio" : "Mandato nella serata aperta"
                    toast.show("\(done): \(item.originalName)", .done)
                }
            } catch {
                toast.show("Non riuscito: riprova tra poco.", .refused)
            }
        case .remove:
            do {
                if !item.state.isFinal {
                    _ = try await engine.cancel(id)
                }
                try await deps.store.remove(id)
                var dismissed = deps.preferences.dismissedRecordings
                dismissed.insert(item.recordingID)
                deps.preferences.dismissedRecordings = dismissed
                toast.show("Tolto dalla lista: il video resta in galleria.", .done)
            } catch {
                toast.show("Non si è potuto togliere: riprova.", .refused)
            }
        }
        await reloadItems()
    }

    // MARK: - Derived

    public var rows: [TransferRow] {
        items.map { TransferPresenter.row($0, eventNames: eventNames) }
    }

    public var summary: (text: String, role: ColorRole) {
        TransferPresenter.summary(items)
    }

    public var eveningLine: (text: String, progress: Double?) {
        TransferPresenter.eveningLine(items)
    }

    /// The label for «Modalità serata» and «Connessione».
    public var label: String? { connection.label }
}
