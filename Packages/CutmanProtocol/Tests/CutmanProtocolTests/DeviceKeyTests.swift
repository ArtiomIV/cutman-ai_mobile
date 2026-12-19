import CryptoKit
import Foundation
import Testing

@testable import CutmanProtocol

@Suite("Device key and session signature")
struct DeviceKeyTests {
    /// The server's real test vector (PROTOCOL.md § 5): the message rebuilt
    /// here from challenge.json's nonce and request_session.json's device id
    /// must verify with request_session.json's signature and
    /// request_pairing.json's public key.
    @Test("the server's signature vector verifies over our message")
    func serverVector() throws {
        let challenge = try TestResources.fixtureObject("challenge")
        let session = try TestResources.fixtureObject("request_session")
        let pairing = try TestResources.fixtureObject("request_pairing")
        let nonce = try #require(challenge["nonce"] as? String)
        let deviceID = try #require(session["device_id"] as? String)
        #expect(session["challenge_id"] as? String == challenge["challenge_id"] as? String)

        let message = try SessionMessage.build(nonceBase64: nonce, deviceID: deviceID)
        #expect(message.count == 25 + 32 + 22)
        #expect(message.prefix(25) == Data("cutman-mobile-session-v1\n".utf8))

        let publicKeyText = try #require(pairing["public_key"] as? String)
        let signatureText = try #require(session["signature"] as? String)
        let publicKey = try P256.Signing.PublicKey(derRepresentation: try #require(Data(base64Encoded: publicKeyText)))
        let signature = try P256.Signing.ECDSASignature(
            derRepresentation: try #require(Data(base64Encoded: signatureText)))
        #expect(publicKey.isValidSignature(signature, for: message))

        // Any change to the message breaks it.
        var tampered = message
        tampered[30] ^= 0x01
        #expect(!publicKey.isValidSignature(signature, for: tampered))
        let otherDevice = try SessionMessage.build(nonceBase64: nonce, deviceID: "AAAAAAAAAAAAAAAAAAAAAA")
        #expect(!publicKey.isValidSignature(signature, for: otherDevice))
    }

    @Test("the message refuses a wrong nonce or device id")
    func messageInputs() {
        let nonce = Data(repeating: 7, count: 32)
        #expect(throws: SessionMessage.BuildError.invalidNonce) {
            try SessionMessage.build(nonce: Data(repeating: 7, count: 31), deviceID: "nZD7qyLolFzSogA0227i5w")
        }
        #expect(throws: SessionMessage.BuildError.invalidDeviceID) {
            try SessionMessage.build(nonce: nonce, deviceID: "nZD7qyLolFzSogA0227i5")
        }
        #expect(throws: SessionMessage.BuildError.invalidDeviceID) {
            try SessionMessage.build(nonce: nonce, deviceID: "nZD7qyLolFzSogA0227i5/")
        }
        #expect(throws: SessionMessage.BuildError.invalidNonce) {
            // base64url instead of standard base64
            try SessionMessage.build(
                nonceBase64: "H7tKgLjXY7vhGONeCsVlLynttRnQyKzqDoW0ahO6DWI", deviceID: "nZD7qyLolFzSogA0227i5w")
        }
        #expect(throws: SessionMessage.BuildError.invalidNonce) {
            try SessionMessage.build(nonceBase64: "not base64!", deviceID: "nZD7qyLolFzSogA0227i5w")
        }
    }

    @Test("a software key signs what its public key verifies")
    func softwareRoundTrip() throws {
        let key = SoftwareDeviceKey()
        let message = try SessionMessage.build(nonce: Data(repeating: 1, count: 32), deviceID: "nZD7qyLolFzSogA0227i5w")
        let signature = try key.sign(message)
        let publicKey = try P256.Signing.PublicKey(derRepresentation: key.publicKeyDER)
        #expect(publicKey.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: signature), for: message))
        #expect(signature.count <= 72)
    }

    @Test("a key never prints its private material")
    func keysAreRedacted() throws {
        let key = SoftwareDeviceKey()
        let raw = key.rawRepresentation
        let rawForms = [raw.base64EncodedString(), raw.map { String(format: "%02x", $0) }.joined(), "\(Array(raw))"]
        for text in allRenderings(of: key) + allRenderings(of: [key as any DeviceKey]) {
            #expect(text.contains("<private>"), "\(text)")
            for form in rawForms {
                #expect(!text.contains(form))
            }
        }
        #expect(String(describing: key) == "SoftwareDeviceKey(<private>)")
    }

    @Test("publicKeyDER is a 91-byte P-256 SubjectPublicKeyInfo")
    func publicKeyShape() throws {
        let key = SoftwareDeviceKey()
        #expect(key.publicKeyDER.count == 91)
        #expect(key.publicKeyDER.prefix(26) == SPKIPin.p256SPKIPrefix)
        _ = try P256.Signing.PublicKey(derRepresentation: key.publicKeyDER)
        #expect(Data(base64Encoded: key.publicKeyBase64) == key.publicKeyDER)
    }

    @Test("SessionMessage.signature gives a base64 DER signature")
    func signatureHelper() throws {
        let key = SoftwareDeviceKey()
        let nonce = Data(repeating: 9, count: 32).base64EncodedString()
        let text = try SessionMessage.signature(nonceBase64: nonce, deviceID: "nZD7qyLolFzSogA0227i5w", key: key)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: try #require(Data(base64Encoded: text)))
        let message = try SessionMessage.build(nonceBase64: nonce, deviceID: "nZD7qyLolFzSogA0227i5w")
        #expect(try P256.Signing.PublicKey(derRepresentation: key.publicKeyDER).isValidSignature(signature, for: message))
    }

    @Test("the store creates one software key and then reuses it")
    func storeReusesTheKey() throws {
        let store = InMemorySecretStore()
        let first = try DeviceKeyStore.loadOrCreate(in: store, useSecureEnclave: false, allowSoftwareKey: true)
        #expect(first is SoftwareDeviceKey)
        let stored = try #require(try store.data(for: DeviceKeyStore.storageKey))
        #expect(stored.first == 2)
        let second = try DeviceKeyStore.loadOrCreate(in: store, useSecureEnclave: false, allowSoftwareKey: true)
        #expect(second.publicKeyDER == first.publicKeyDER)
        // An existing key wins even if the Secure Enclave is preferred now.
        let third = try DeviceKeyStore.loadOrCreate(in: store, useSecureEnclave: true, allowSoftwareKey: true)
        #expect(third.publicKeyDER == first.publicKeyDER)

        try DeviceKeyStore.delete(from: store)
        #expect(try store.data(for: DeviceKeyStore.storageKey) == nil)
        let fresh = try DeviceKeyStore.loadOrCreate(in: store, useSecureEnclave: false, allowSoftwareKey: true)
        #expect(fresh.publicKeyDER != first.publicKeyDER)
    }

    @Test("without a Secure Enclave, a software key needs explicit permission")
    func softwareKeyNeedsPermission() throws {
        let store = InMemorySecretStore()
        #expect(throws: DeviceKeyError.secureEnclaveUnavailable) {
            try DeviceKeyStore.loadOrCreate(in: store, useSecureEnclave: false, allowSoftwareKey: false)
        }
        #expect(store.keys.isEmpty)
        _ = try DeviceKeyStore.loadOrCreate(in: store, useSecureEnclave: false, allowSoftwareKey: true)
        #expect(throws: DeviceKeyError.secureEnclaveUnavailable) {
            try DeviceKeyStore.loadOrCreate(in: store, useSecureEnclave: false, allowSoftwareKey: false)
        }
    }

    @Test("load never creates a key: missing is an error, an existing one is returned")
    func loadNeverCreates() throws {
        let store = InMemorySecretStore()
        #expect(throws: DeviceKeyError.missing) { try DeviceKeyStore.load(from: store) }
        #expect(store.keys.isEmpty, "nothing created")
        let made = try DeviceKeyStore.loadOrCreate(in: store, useSecureEnclave: false, allowSoftwareKey: true)
        #expect(try DeviceKeyStore.load(from: store).publicKeyDER == made.publicKeyDER)
    }

    @Test("a stored key that cannot be read is an error, never silently replaced")
    func unreadableKey() throws {
        for garbage in [Data(), Data([9, 1, 2]), Data([2, 1, 2, 3]), Data([1, 1, 2, 3])] {
            let store = InMemorySecretStore()
            try store.set(garbage, for: DeviceKeyStore.storageKey)
            #expect(throws: DeviceKeyError.self) {
                try DeviceKeyStore.loadOrCreate(in: store, useSecureEnclave: false, allowSoftwareKey: true)
            }
            #expect(try store.data(for: DeviceKeyStore.storageKey) == garbage)
        }
    }

    /// Runs where a Secure Enclave exists: under `swift test` on a Mac with a
    /// T2 or Apple silicon (such as the build Mac). Skipped on a Mac without
    /// one. (The simulator on such a Mac has one too: the app-hosted
    /// Keychain test covers that path.)
    @Test("a Secure Enclave key signs, persists and restores", .enabled(if: SecureEnclave.isAvailable))
    func secureEnclaveKey() throws {
        let store = InMemorySecretStore()
        let key = try DeviceKeyStore.loadOrCreate(in: store, useSecureEnclave: true, allowSoftwareKey: false)
        #expect(key is SecureEnclaveDeviceKey)
        let stored = try #require(try store.data(for: DeviceKeyStore.storageKey))
        #expect(stored.first == 1)
        for text in allRenderings(of: key) {
            #expect(!text.contains("dataRepresentation") && text.contains("SecureEnclaveDeviceKey(<private>)"), "\(text)")
        }
        #expect(key.publicKeyDER.count == 91)

        let message = try SessionMessage.build(nonce: Data(repeating: 3, count: 32), deviceID: "nZD7qyLolFzSogA0227i5w")
        let signature = try P256.Signing.ECDSASignature(derRepresentation: try key.sign(message))
        let publicKey = try P256.Signing.PublicKey(derRepresentation: key.publicKeyDER)
        #expect(publicKey.isValidSignature(signature, for: message))

        // Restored from the stored blob: same key, even with software keys forbidden.
        let restored = try DeviceKeyStore.loadOrCreate(in: store, useSecureEnclave: true, allowSoftwareKey: false)
        #expect(restored is SecureEnclaveDeviceKey)
        #expect(restored.publicKeyDER == key.publicKeyDER)
        let again = try P256.Signing.ECDSASignature(derRepresentation: try restored.sign(message))
        #expect(publicKey.isValidSignature(again, for: message))
    }

    @Test("«Scollega» moves the key: the blob restores the same key elsewhere; the slot can then go")
    func storedBlobMoves() throws {
        let store = InMemorySecretStore()
        #expect(try DeviceKeyStore.storedBlob(in: store) == nil)
        let key = try DeviceKeyStore.loadOrCreate(in: store, useSecureEnclave: false, allowSoftwareKey: true)
        let blob = try #require(try DeviceKeyStore.storedBlob(in: store))
        try DeviceKeyStore.delete(from: store)
        let moved = try DeviceKeyStore.key(fromStoredBlob: blob)
        #expect(moved.publicKeyDER == key.publicKeyDER)
        let message = try SessionMessage.build(nonce: Data(repeating: 7, count: 32), deviceID: "nZD7qyLolFzSogA0227i5w")
        let signature = try P256.Signing.ECDSASignature(derRepresentation: try moved.sign(message))
        #expect(try P256.Signing.PublicKey(derRepresentation: key.publicKeyDER).isValidSignature(signature, for: message))
        // The slot is empty: pairing again makes a NEW key, never the moved one.
        let next = try DeviceKeyStore.loadOrCreate(in: store, useSecureEnclave: false, allowSoftwareKey: true)
        #expect(next.publicKeyDER != key.publicKeyDER)
        #expect(throws: DeviceKeyError.unreadableStoredKey) { try DeviceKeyStore.key(fromStoredBlob: Data([9, 1, 2])) }
        #expect(throws: DeviceKeyError.unreadableStoredKey) { try DeviceKeyStore.key(fromStoredBlob: Data()) }
    }

    @Test("the public entry point creates a Secure Enclave key whenever there is one")
    func publicEntryPointPrefersTheSecureEnclave() throws {
        let store = InMemorySecretStore()
        let key = try DeviceKeyStore.loadOrCreate(in: store)
        #expect((key is SecureEnclaveDeviceKey) == SecureEnclave.isAvailable)
        let stored = try #require(try store.data(for: DeviceKeyStore.storageKey))
        #expect(stored.first == (SecureEnclave.isAvailable ? 1 : 2))
        // Loading again through the public entry point gives the same key.
        #expect(try DeviceKeyStore.loadOrCreate(in: store).publicKeyDER == key.publicKeyDER)
    }
}
