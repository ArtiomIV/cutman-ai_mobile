import CutmanProtocol
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

@Suite("Connection status from GET /me")
struct ConnectionStatusTests {
    private func me(assigned: Bool, label: String?, event: EventRef?) -> MeOut {
        MeOut(deviceID: "D" + String(repeating: "a", count: 21), deviceName: "iPhone", label: label, assigned: assigned, event: event)
    }

    private func api(_ status: Int, _ code: APIErrorCode) -> MobileAPIError {
        .api(APIError(httpStatus: status, code: code, message: "x"))
    }

    @Test("answers")
    func answers() {
        let event = EventRef(eventID: "ev", name: "Mestre 19/12")
        #expect(ConnectionStatus(me: .success(me(assigned: true, label: "CAM2", event: event)))
            == .connected(label: "CAM2", eventName: "Mestre 19/12"))
        #expect(ConnectionStatus(me: .success(me(assigned: false, label: nil, event: event)))
            == .notInEvening(eventName: "Mestre 19/12"))
        #expect(ConnectionStatus(me: .success(me(assigned: false, label: nil, event: nil))) == .noEvening)
    }

    @Test("errors")
    func errors() {
        #expect(ConnectionStatus(me: .failure(.transport(.timedOut))) == .unreachable)
        #expect(ConnectionStatus(me: .failure(.transport(.cannotConnectToHost))) == .unreachable)
        #expect(ConnectionStatus(me: .failure(.serverIdentityMismatch)) == .identityChanged)
        #expect(ConnectionStatus(me: .failure(api(401, .deviceRevoked))) == .pairingLost)
        #expect(ConnectionStatus(me: .failure(api(401, .deviceUnknown))) == .pairingLost)
        #expect(ConnectionStatus(me: .failure(api(401, .signatureInvalid))) == .pairingLost)
        #expect(ConnectionStatus(me: .failure(api(408, .requestTimeout))) == .unreachable)
        #expect(ConnectionStatus(me: .failure(api(503, .serverBusy))) == .regiaProblem)
        #expect(ConnectionStatus(me: .failure(api(500, .internalError))) == .regiaProblem)
        #expect(ConnectionStatus(me: .failure(.invalidResponse(httpStatus: 200))) == .regiaProblem)
    }

    static let all: [ConnectionStatus] = [
        .off, .notPaired, .checking, .connected(label: "CAM2", eventName: "Mestre 19/12"),
        .notInEvening(eventName: "Mestre"), .noEvening, .unreachable, .regiaProblem, .pairingLost, .identityChanged,
    ]

    @Test("every status has its pill, colour and (but connected) an explanation", arguments: Self.all)
    func texts(status: ConnectionStatus) {
        #expect(!status.pillText.isEmpty && !status.shortText.isEmpty)
        switch status {
        case .connected:
            #expect(status.role == .delivered && status.explanation == nil)
            #expect(status.pillText == "Collegato · Wi-Fi")
            #expect(status.shortText == "CAM2 · Mestre 19/12 · collegato")
            #expect(status.label == "CAM2")
        case .off:
            #expect(status.pillText == "Regia non in uso" && status.role == .neutral && status.explanation == nil)
        case .notPaired:
            #expect(status.pillText == "Nessuna regia" && status.role == .neutral)
        case .checking, .noEvening:
            #expect(status.role == .neutral)
        default:
            #expect(status.role == .stopped)
            #expect(status.explanation?.isEmpty == false)
        }
    }

    @Test("not in the evening says what the regia must do")
    func notInEvening() {
        let text = ConnectionStatus.notInEvening(eventName: "Mestre").explanation ?? ""
        #expect(text.hasPrefix("Non sei nella serata: in regia devono premere «Aggiungi»"))
        #expect(ConnectionStatus.pairingLost.needsNewQR)
        #expect(!ConnectionStatus.unreachable.needsNewQR)
    }

    @Test("another computer at the regia's address: «riprovo da solo», the scan only a secondary action")
    func identityChangedIsHonest() {
        let status = ConnectionStatus.identityChanged
        #expect(!status.needsNewQR, "never «Inquadra il QR nuovo» as the main action while it retries")
        #expect(status.pillText == "Risponde un altro computer")
        #expect(status.explanation?.contains("riprovo da solo") == true)
        #expect(StopReason.serverIdentityChanged.label.contains("riprovo da solo"))
        #expect(!StopReason.serverIdentityChanged.label.hasPrefix("La regia ha cambiato identità"))
    }

    @Test("the evening's name is known only when the regia said it")
    func eventName() {
        #expect(ConnectionStatus.connected(label: "CAM2", eventName: "Mestre").eventName == "Mestre")
        #expect(ConnectionStatus.notInEvening(eventName: "Mestre").eventName == "Mestre")
        #expect(ConnectionStatus.noEvening.eventName == nil && ConnectionStatus.unreachable.eventName == nil)
    }
}

@Suite("QR scan: only CutManAI pairing QRs pass")
struct QRScanTests {
    @Test("a valid pairing QR")
    func valid() throws {
        guard case .invite(let invite) = QRScan.evaluate(inviteURI()) else {
            Issue.record("refused")
            return
        }
        #expect(invite.hosts == ["192.168.1.20", "10.42.0.1"])
        #expect(invite.name == "PC di regia")
    }

    @Test(
        "another app's QR",
        arguments: [
            "https://example.com/x", "WIFI:T:WPA;S:Palazzetto;P:segreto;;", "hello world", "", "   ",
            "cutmanx://pair?v=1", "mailto:a@b.c", String(repeating: "x", count: 5000),
        ])
    func notCutman(payload: String) {
        #expect(QRScan.evaluate(payload) == .refused("Questo non è un QR di CutManAI"))
    }

    @Test("a CutManAI QR of another protocol version")
    func otherVersion() {
        #expect(QRScan.evaluate(inviteURI(version: "2")) == .refused(QRScan.otherVersion))
    }

    @Test(
        "a broken CutManAI QR",
        arguments: [
            "cutman://pair", "cutman://pair?v=1", "cutman://pair?v=1&host=1.2.3.4&port=8711",
            "cutman://other?v=1", "cutman://pair?v=1&host=999.1.1.1&port=8711&spki=x&code=y&name=z",
        ])
    func broken(payload: String) {
        let outcome = QRScan.evaluate(payload)
        if payload.hasPrefix("cutman://other") {
            #expect(outcome == .refused(QRScan.notCutman))
        } else {
            #expect(outcome == .refused(QRScan.invalid))
        }
    }

    @Test("the same QR is handled once per interval; another at once")
    func debounce() {
        var debouncer = ScanDebouncer(interval: 2)
        let t0 = Date(timeIntervalSince1970: 1000)
        var handled: [Bool] = []
        for (payload, offset) in [("a", 0.0), ("a", 0.5), ("b", 0.6), ("a", 0.7), ("a", 2.8)] {
            handled.append(debouncer.shouldHandle(payload, at: t0.addingTimeInterval(offset)))
        }
        #expect(handled == [true, false, true, true, true])
    }
}

@Suite("Pairing record")
struct PairingRecordTests {
    @Test("saved, read back, deleted; garbage reads as none")
    func roundTrip() throws {
        let secrets = InMemorySecretStore()
        let store = PairingRecordStore(store: secrets)
        #expect(store.load() == nil)
        let record = PairingRecord(
            deviceID: "dev", hosts: ["192.168.1.20", "10.42.0.1"], port: 8711, spkiPin: "pin",
            regiaName: "PC di regia", pairedAt: Date(timeIntervalSince1970: 1_000_000))
        try store.save(record)
        #expect(store.load() == record)
        #expect(record.endpoint?.baseURL.absoluteString == "https://192.168.1.20:8711/m/v1")
        try secrets.set(Data("garbage".utf8), for: PairingRecordStore.storageKey)
        #expect(store.load() == nil)
        try store.delete()
        #expect(secrets.keys.isEmpty)
    }

    @Test("same registration = same device id and same regia key")
    func sameRegistration() {
        let a = PairingRecord(deviceID: "d", hosts: ["1.1.1.1"], port: 1, spkiPin: "p", regiaName: "A", pairedAt: Date())
        var b = a
        b.hosts = ["2.2.2.2"]
        #expect(a.isSameRegistration(as: b))
        b.spkiPin = "q"
        #expect(!a.isSameRegistration(as: b))
    }

    @Test("the phone's name loses what the regia refuses")
    func safeName() {
        #expect(LivePairingService.safeName("iPhone di Marco") == "iPhone di Marco")
        #expect(LivePairingService.safeName("a\u{202E}b\nc") == "abc")
        #expect(LivePairingService.safeName("a\u{061C}b") == "ab", "U+061C, contract v1.2 § 2")
        #expect(LivePairingService.safeName("\u{0007}") == "iPhone")
        #expect(LivePairingService.safeName(String(repeating: "é", count: 100)).unicodeScalars.count == 64)
    }
}
