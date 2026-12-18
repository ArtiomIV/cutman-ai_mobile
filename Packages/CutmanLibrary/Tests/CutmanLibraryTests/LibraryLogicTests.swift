import CryptoKit
import Foundation
import Photos
import Testing

@testable import CutmanLibrary

// The pure parts of CutmanLibrary. Nothing here touches the photo library at
// run time (macOS `swift test` has none to grant): the PhotoKit paths are
// tested on the simulator, in CutmanMobileTests/PhotoLibraryTests.swift.

@Suite("recording_id")
struct RecordingIDTests {
    private let base64url = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")

    @Test("pk1- + base64url(sha256(localIdentifier)): 47 characters, inside the contract's 128")
    func format() {
        let id = RecordingID.make(localIdentifier: "6F3A1C2B-1234-4ABC-9DEF-0123456789AB/L0/001")
        #expect(id.count == RecordingID.length)
        #expect(id.count <= 128)
        #expect(id.hasPrefix("pk1-"))
        #expect(id.dropFirst(4).allSatisfy { base64url.contains($0) })
    }

    @Test("equals an independent computation")
    func independent() {
        let local = "ABCD/L0/001"
        let digest = Data(SHA256.hash(data: Data(local.utf8)))
        let expected = "pk1-" + digest.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        #expect(RecordingID.make(localIdentifier: local) == expected)
    }

    @Test("stable for a recording, different between recordings, never the identifier itself")
    func stableAndPrivate() {
        let local = "6F3A1C2B-1234-4ABC-9DEF-0123456789AB/L0/001"
        #expect(RecordingID.make(localIdentifier: local) == RecordingID.make(localIdentifier: local))
        #expect(RecordingID.make(localIdentifier: local) != RecordingID.make(localIdentifier: local + "x"))
        let id = RecordingID.make(localIdentifier: local)
        #expect(!id.contains("6F3A1C2B"))
        #expect(!id.contains("L0"))
        #expect(LibraryVideo(
            localIdentifier: local, creationDate: nil, duration: 1, originalFilename: nil, originalSize: nil,
            isEdited: false
        ).recordingID == id)
    }
}

@Suite("Library authorization")
struct LibraryAuthorizationTests {
    @Test("PhotoKit statuses map to what the app needs")
    func mapping() {
        #expect(LibraryAuthorization(.notDetermined) == .notDetermined)
        #expect(LibraryAuthorization(.restricted) == .restricted)
        #expect(LibraryAuthorization(.denied) == .denied)
        #expect(LibraryAuthorization(.limited) == .limited)
        #expect(LibraryAuthorization(.authorized) == .full)
    }

    @Test("limited access lists the chosen videos but cannot see new recordings")
    func capabilities() {
        #expect(LibraryAuthorization.allCases.filter(\.canRead) == [.limited, .full])
        #expect(LibraryAuthorization.allCases.filter(\.canSeeNewRecordings) == [.full])
    }
}

@Suite("Original resource")
struct OriginalResourceTests {
    @Test("the original is the `.video` resource, also when an edit added a rendered version")
    func pick() {
        #expect(OriginalResource.pick([.video]) == 0)
        #expect(OriginalResource.pick([.fullSizeVideo, .adjustmentData, .video]) == 2)
        #expect(OriginalResource.pick([.fullSizeVideo]) == nil)
        #expect(OriginalResource.pick([]) == nil)
    }

    @Test("edited = a rendered version or edit data next to the original")
    func edited() {
        #expect(!OriginalResource.isEdited([.video]))
        #expect(OriginalResource.isEdited([.video, .fullSizeVideo, .adjustmentData]))
        #expect(OriginalResource.isEdited([.video, .adjustmentData]))
    }
}

@Suite("Reading errors")
struct OriginalReadErrorTests {
    @Test("network access required (3164) = the original is only in iCloud")
    func iCloud() {
        let error = NSError(domain: PHPhotosErrorDomain, code: PHPhotosError.Code.networkAccessRequired.rawValue)
        #expect(PHPhotosError.Code.networkAccessRequired.rawValue == 3164)
        #expect(OriginalReadError.classify(error) == .notOnDevice)
        let wrapped = NSError(domain: "CloudPhotoLibraryErrorDomain", code: 80, userInfo: [NSUnderlyingErrorKey: error])
        #expect(OriginalReadError.classify(wrapped) == .notOnDevice)
    }

    @Test("other errors keep their domain and code")
    func others() {
        #expect(
            OriginalReadError.classify(NSError(domain: PHPhotosErrorDomain, code: PHPhotosError.Code.userCancelled.rawValue))
                == .cancelled)
        #expect(OriginalReadError.classify(NSError(domain: "X", code: 7)) == .failed(domain: "X", code: 7))
    }
}

@Suite("Automatic sending filter")
struct AutoSendFilterTests {
    private let switchedOn = Date(timeIntervalSince1970: 1_800_000_000)

    private func video(_ id: String, _ offset: TimeInterval?) -> LibraryVideo {
        LibraryVideo(
            localIdentifier: id, creationDate: offset.map { switchedOn.addingTimeInterval($0) }, duration: 3,
            originalFilename: "\(id).MOV", originalSize: nil, isEdited: false)
    }

    @Test("only videos created at or after the switch, each once")
    func admit() {
        var filter = AutoSendFilter(cutoff: AutoSendCutoff(enabledAt: switchedOn))
        let first = filter.admit([video("old", -60), video("same", 0), video("new", 5), video("undated", nil)])
        #expect(first.map(\.localIdentifier) == ["same", "new"])
        let second = filter.admit([video("new", 5), video("newer", 30), video("old", -60)])
        #expect(second.map(\.localIdentifier) == ["newer"], "a video already yielded never comes back")
        #expect(filter.admit([]).isEmpty)
    }
}
