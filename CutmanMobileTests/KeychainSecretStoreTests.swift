import CutmanProtocol
import Foundation
import Security
import Testing

/// The real Keychain, on the simulator, inside the app (macOS `swift test`
/// cannot rely on the login keychain). Each test uses its own service name
/// and removes what it wrote.
@Suite("Keychain secret store", .serialized)
struct KeychainSecretStoreTests {
    private func makeStore() -> KeychainSecretStore {
        KeychainSecretStore(service: "com.artiomivanov.cutmanai.tests.\(UUID().uuidString)")
    }

    @Test("set, read, overwrite and delete")
    func roundTrip() throws {
        let store = makeStore()
        defer { try? store.delete("token") }
        #expect(try store.data(for: "token") == nil)

        try store.set(Data("first".utf8), for: "token")
        #expect(try store.data(for: "token") == Data("first".utf8))

        try store.set("second", for: "token")
        #expect(try store.string(for: "token") == "second")

        try store.delete("token")
        #expect(try store.data(for: "token") == nil)
        // Deleting what is not there is not an error.
        try store.delete("token")
    }

    @Test("items are readable after the first unlock, on this device only")
    func accessibility() throws {
        let store = makeStore()
        defer { try? store.delete("session") }
        try store.set("value", for: "session")
        #expect(try store.accessibility(of: "session") == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))
        // An overwrite keeps the same class.
        try store.set("other", for: "session")
        #expect(try store.accessibility(of: "session") == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))
    }

    @Test("keys and services are separate")
    func separation() throws {
        let first = makeStore()
        let second = makeStore()
        defer {
            try? first.delete("a")
            try? first.delete("b")
            try? second.delete("a")
        }
        try first.set("1", for: "a")
        try first.set("2", for: "b")
        try second.set("3", for: "a")
        #expect(try first.string(for: "a") == "1")
        #expect(try first.string(for: "b") == "2")
        #expect(try second.string(for: "a") == "3")
    }

    @Test("the device key is created once and found again in the Keychain")
    func deviceKey() throws {
        let store = makeStore()
        defer { try? DeviceKeyStore.delete(from: store) }
        let key = try DeviceKeyStore.loadOrCreate(in: store)
        let again = try DeviceKeyStore.loadOrCreate(in: store)
        #expect(again.publicKeyDER == key.publicKeyDER)
        #expect(key.publicKeyDER.count == 91)
        #if targetEnvironment(simulator)
            // No Secure Enclave on the simulator: the software fallback.
            #expect(key is SoftwareDeviceKey)
        #endif
    }
}
