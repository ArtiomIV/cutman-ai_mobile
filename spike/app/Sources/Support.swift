// M0 spike (T16.2), THROWAWAY: settings, paths, app state, event log, pin.
import CryptoKit
import Foundation
import Security
import UIKit

// MARK: - Settings (UserDefaults: thread-safe, read from the delegate queue too)

enum SettingsKey {
    static let host = "spike.host"
    static let port = "spike.port"
    static let pin = "spike.pin"
    static let partMB = "spike.partMB"
    static let syntheticMB = "spike.syntheticMB"
}

enum Settings {
    static var host: String {
        get { UserDefaults.standard.string(forKey: SettingsKey.host) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: SettingsKey.host) }
    }
    static var port: Int {
        get { UserDefaults.standard.object(forKey: SettingsKey.port) as? Int ?? 8711 }
        set { UserDefaults.standard.set(newValue, forKey: SettingsKey.port) }
    }
    static var pin: String {
        get { UserDefaults.standard.string(forKey: SettingsKey.pin) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: SettingsKey.pin) }
    }
    static var partMB: Int {
        get { UserDefaults.standard.object(forKey: SettingsKey.partMB) as? Int ?? 64 }
        set { UserDefaults.standard.set(newValue, forKey: SettingsKey.partMB) }
    }

    /// Parses a server line `cutmanprova://HOST:PORT?pin=PIN`.
    static func parseServerLine(_ text: String) -> (host: String, port: Int, pin: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed), components.scheme == "cutmanprova",
            let host = components.host, !host.isEmpty, let port = components.port,
            let pin = components.queryItems?.first(where: { $0.name == "pin" })?.value, pin.count == 43
        else { return nil }
        return (host, port, pin)
    }
}

// MARK: - Paths

enum Paths {
    /// Application Support/spike: jobs and part files. Default data protection
    /// (complete until first unlock), never `.complete`: the parts must stay
    /// readable with the screen locked.
    static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "spike", directoryHint: .isDirectory)
    }
    static var jobsFile: URL { support.appending(path: "jobs.json") }
    static func partsDir(_ localId: String) -> URL {
        support.appending(path: "parts", directoryHint: .isDirectory).appending(path: localId, directoryHint: .isDirectory)
    }
    static func partFile(_ localId: String, _ part: Int) -> URL {
        partsDir(localId).appending(path: String(format: "%05d.part", part))
    }
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static let protection: [FileAttributeKey: Any] = [
        .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
    ]

    static func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: protection)
    }
}

// MARK: - App state, readable off the main thread

/// The app's state as last seen by the lifecycle notifications: the delegate
/// callbacks run on the session's queue and cannot ask UIApplication.
final class AppStateBox: @unchecked Sendable {
    static let shared = AppStateBox()
    private let lock = NSLock()
    private var value = "unknown"

    var state: String { lock.withLock { value } }

    func set(_ state: String) {
        lock.withLock { value = state }
    }

    static func name(_ state: UIApplication.State) -> String {
        switch state {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }
}

// MARK: - Event log

struct LogEntry: Sendable, Identifiable {
    let id: Int
    let time: Date
    let state: String
    let event: String
    let text: String
}

/// Every event, appended to Documents/spike-events.csv (wall-clock ms, joinable
/// with the server's events.csv) and kept in memory for the screen.
final class EventLog: @unchecked Sendable {
    static let shared = EventLog()

    /// One id per process: a new value means iOS (or the user) started the app again.
    let launchId = String(UUID().uuidString.prefix(6))
    let fileURL: URL
    private let lock = NSLock()
    private var entries: [LogEntry] = []
    private var nextId = 0
    private var handle: FileHandle?
    private static let header =
        "ts_ms,ts,launch,app_state,event,upload,part,task,bytes,http,result,error,detail\n"

    private init() {
        fileURL = Paths.documents.appending(path: "spike-events.csv")
        openFile()
    }

    private func openFile() {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(
                atPath: fileURL.path, contents: Data(Self.header.utf8), attributes: Paths.protection)
        }
        handle = try? FileHandle(forWritingTo: fileURL)
        _ = try? handle?.seekToEnd()
    }

    func log(
        _ event: String,
        upload: String = "",
        part: Int? = nil,
        task: Int? = nil,
        bytes: Int64? = nil,
        http: Int? = nil,
        result: String = "",
        error: String = "",
        detail: String = ""
    ) {
        let now = Date()
        let ms = Int64((now.timeIntervalSince1970 * 1000).rounded())
        let state = AppStateBox.shared.state
        let fields: [String] = [
            String(ms), Self.iso.string(from: now), launchId, state, event, upload,
            part.map(String.init) ?? "", task.map(String.init) ?? "", bytes.map(String.init) ?? "",
            http.map(String.init) ?? "", result, error, detail,
        ]
        let line = fields.map(Self.csvField).joined(separator: ",") + "\n"
        var summary = event
        if !upload.isEmpty { summary += " \(upload)" }
        if let part { summary += " p\(part)" }
        if let task { summary += " t\(task)" }
        if let bytes { summary += " \(Self.mb(bytes))" }
        if let http { summary += " HTTP \(http)" }
        if !result.isEmpty { summary += " \(result)" }
        if !error.isEmpty { summary += " [\(error)]" }
        if !detail.isEmpty { summary += " \(detail)" }
        lock.withLock {
            try? handle?.write(contentsOf: Data(line.utf8))
            entries.append(LogEntry(id: nextId, time: now, state: state, event: event, text: summary))
            nextId += 1
            if entries.count > 3000 { entries.removeFirst(entries.count - 3000) }
        }
    }

    func recent(_ limit: Int) -> [LogEntry] {
        lock.withLock { Array(entries.suffix(limit).reversed()) }
    }

    var count: Int { lock.withLock { nextId } }

    func clear() {
        lock.withLock {
            try? handle?.close()
            try? FileManager.default.removeItem(at: fileURL)
            entries.removeAll()
            openFile()
        }
        log("log_cleared")
    }

    static func mb(_ bytes: Int64) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }

    private static func csvField(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

// MARK: - Errors as text

func describe(_ error: (any Error)?) -> String {
    guard let error else { return "" }
    let ns = error as NSError
    var text = "\(ns.domain) \(ns.code)"
    if let reason = ns.userInfo[NSURLErrorBackgroundTaskCancelledReasonKey] as? Int {
        let name =
            switch reason {
            case NSURLErrorCancelledReasonUserForceQuitApplication: "user force-quit the app"
            case NSURLErrorCancelledReasonBackgroundUpdatesDisabled: "background updates disabled"
            case NSURLErrorCancelledReasonInsufficientSystemResources: "insufficient system resources"
            default: "reason \(reason)"
            }
        text += " (background task cancelled: \(name))"
    }
    if let failing = ns.userInfo[NSURLErrorFailingURLStringErrorKey] as? String {
        text += " url=\(failing)"
    }
    return text
}

// MARK: - SPKI pin (a copy of the formula, the spike uses no package of the app)

/// base64url(sha256(SubjectPublicKeyInfo DER)), no padding: the server's pin.
enum Pin {
    /// DER header of a P-256 SubjectPublicKeyInfo; the 65-byte X9.63 point follows.
    private static let p256Prefix = Data([
        0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A,
        0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
    ])

    static func pin(ofLeafOf trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
            let key = SecCertificateCopyKey(leaf),
            let attributes = SecKeyCopyAttributes(key) as? [CFString: Any],
            (attributes[kSecAttrKeyType] as? String) == (kSecAttrKeyTypeECSECPrimeRandom as String),
            (attributes[kSecAttrKeySizeInBits] as? NSNumber)?.intValue == 256,
            let point = SecKeyCopyExternalRepresentation(key, nil) as Data?, point.count == 65, point.first == 0x04
        else { return nil }
        return base64url(Data(SHA256.hash(data: p256Prefix + point)))
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The decision for one challenge. Never "accept all": a server trust is
    /// accepted only if its leaf key has exactly the configured pin.
    static func decide(_ challenge: URLAuthenticationChallenge) -> (
        disposition: URLSession.AuthChallengeDisposition, credential: URLCredential?, result: String
    ) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust else {
            return (.cancelAuthenticationChallenge, nil, "refused: method \(space.authenticationMethod)")
        }
        let expected = Settings.pin
        guard let got = pin(ofLeafOf: trust) else {
            return (.cancelAuthenticationChallenge, nil, "refused: leaf key is not P-256")
        }
        guard !expected.isEmpty, got == expected else {
            return (.cancelAuthenticationChallenge, nil, "refused: pin mismatch (server \(got.prefix(8))...)")
        }
        return (.useCredential, URLCredential(trust: trust), "ok")
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

extension SHA256.Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
