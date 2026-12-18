#if os(macOS)
    import Foundation
    import Testing

    @testable import CutmanProtocol

    /// The pinned client against a real TLS server: LibreSSL's
    /// `openssl s_server -WWW` (shipped with macOS), with a P-256 certificate
    /// made for the run and its pin computed by openssl. This exercises the
    /// URLSession handshake, `PinnedSessionDelegate` and the mapping of a
    /// refused key to `serverIdentityMismatch`. macOS `swift test` only (no
    /// processes on iOS); the real Python server comes in T16.9.
    @Suite("Pinned client over real TLS", .serialized)
    struct RealTLSTests {
        @Test("the pinned key is accepted and the answer decodes")
        func pinnedKeyIsAccepted() async throws {
            let server = try await OpenSSLServer.start()
            defer { server.stop() }
            let endpoint = try #require(MobileEndpoint(host: "127.0.0.1", port: server.port))
            let client = MobileAPIClient(endpoint: endpoint, pin: server.pin)
            let health = try await client.health()
            #expect(health.isCompatibleRegia)
            #expect(health.serverVersion == "3.0.0")
        }

        @Test("another key is refused as serverIdentityMismatch, before any byte of HTTP")
        func otherKeyIsRefused() async throws {
            let server = try await OpenSSLServer.start()
            defer { server.stop() }
            let endpoint = try #require(MobileEndpoint(host: "127.0.0.1", port: server.port))
            // The pin of an unrelated P-256 certificate (Resources/Pinning/p256_b.der).
            let client = MobileAPIClient(endpoint: endpoint, pin: "Xo_Y6mAp5Ariu-TLo_EuhuXU58zc5TX3yewPcoM-rnM")
            await #expect(throws: MobileAPIError.serverIdentityMismatch) { try await client.health() }
            // A pin of the right key in the wrong encoding is refused too.
            let standard = MobileAPIClient(
                endpoint: endpoint,
                pin: server.pin.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "=")
            await #expect(throws: MobileAPIError.serverIdentityMismatch) { try await standard.health() }
        }

        @Test("no server is a transport error, not an identity mismatch")
        func noServer() async throws {
            let server = try await OpenSSLServer.start()
            let port = server.port
            server.stop()
            let endpoint = try #require(MobileEndpoint(host: "127.0.0.1", port: port))
            let client = MobileAPIClient(endpoint: endpoint, pin: "Xo_Y6mAp5Ariu-TLo_EuhuXU58zc5TX3yewPcoM-rnM")
            await #expect(throws: MobileAPIError.transport(.cannotConnectToHost)) { try await client.health() }
        }
    }

    /// `openssl s_server -WWW` serving `<dir>/www/m/v1/health` (health.json).
    final class OpenSSLServer: @unchecked Sendable {
        // @unchecked: `process` is touched only by start/stop on the test's task;
        // `output` has its own lock.
        let port: Int
        let pin: String
        private let process: Process
        private let directory: URL

        private init(port: Int, pin: String, process: Process, directory: URL) {
            self.port = port
            self.pin = pin
            self.process = process
            self.directory = directory
        }

        static func start() async throws -> OpenSSLServer {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("cutman-tls-\(UUID().uuidString)")
            let www = directory.appendingPathComponent("www")
            try FileManager.default.createDirectory(
                at: www.appendingPathComponent("m/v1"), withIntermediateDirectories: true)
            try TestResources.fixture("health").write(to: www.appendingPathComponent("m/v1/health"))

            func path(_ name: String) -> String { directory.appendingPathComponent(name).path }
            try openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", path("key.pem")])
            try openssl([
                "req", "-new", "-x509", "-key", path("key.pem"), "-subj", "/CN=cutman-tls-test", "-days", "1",
                "-out", path("cert.pem"),
            ])
            try openssl(["x509", "-in", path("cert.pem"), "-pubkey", "-noout"]).write(to: URL(fileURLWithPath: path("pub.pem")))
            try openssl(["pkey", "-pubin", "-in", path("pub.pem"), "-outform", "der", "-out", path("pub.der")])
            let digest = try openssl(["dgst", "-sha256", "-binary", path("pub.der")])
            try #require(digest.count == 32)
            let pin = Base64URL.encode(digest)

            for _ in 0..<5 {
                let port = Int.random(in: 20000...60000)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
                process.arguments = [
                    "s_server", "-accept", String(port), "-cert", path("cert.pem"), "-key", path("key.pem"), "-WWW",
                ]
                process.currentDirectoryURL = www
                let output = LockedText()
                let pipe = Pipe()
                pipe.fileHandleForReading.readabilityHandler = { handle in output.append(handle.availableData) }
                process.standardOutput = pipe
                process.standardError = pipe
                try process.run()
                // Ready when it prints ACCEPT; gone means the port was taken.
                for _ in 0..<100 where process.isRunning && !output.text.contains("ACCEPT") {
                    try await Task.sleep(for: .milliseconds(50))
                }
                if process.isRunning, output.text.contains("ACCEPT") {
                    return OpenSSLServer(port: port, pin: pin, process: process, directory: directory)
                }
                if process.isRunning { process.terminate() }
                pipe.fileHandleForReading.readabilityHandler = nil
            }
            throw OpenSSLError(message: "s_server did not start")
        }

        func stop() {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
            (process.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            try? FileManager.default.removeItem(at: directory)
        }

        /// Runs `/usr/bin/openssl` with arguments (never a shell) and returns stdout.
        @discardableResult
        private static func openssl(_ arguments: [String]) throws -> Data {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            process.arguments = arguments
            let stdout = Pipe()
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw OpenSSLError(message: "openssl \(arguments.first ?? "") failed")
            }
            return data
        }
    }

    struct OpenSSLError: Error {
        let message: String
    }

    final class LockedText: @unchecked Sendable {
        // @unchecked: `data` is only touched under `lock`.
        private let lock = NSLock()
        private var data = Data()

        func append(_ more: Data) {
            lock.withLock { data.append(more) }
        }

        var text: String {
            lock.withLock { String(decoding: data, as: UTF8.self) }
        }
    }
#endif
