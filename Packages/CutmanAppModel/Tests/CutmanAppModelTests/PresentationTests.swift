import CutmanProtocol
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

@Suite("Italian numbers")
struct ScreenFormatTests {
    static let byteCases: [(Int64, String)] = [
        (0, "0 byte"), (1, "1 byte"), (999, "999 byte"), (1_000, "1 kB"), (420_000_000, "420 MB"),
        (999_999_999, "999 MB"), (1_000_000_000, "1 GB"), (1_800_000_000, "1,8 GB"), (1_899_999_999, "1,8 GB"),
        (12_500_000_000, "12 GB"), (3_200_000_000, "3,2 GB"), (-5, "0 byte"),
    ]

    @Test("bytes like the Files app, never rounded up", arguments: Self.byteCases)
    func bytes(count: Int64, expected: String) {
        #expect(ScreenFormat.bytes(count) == expected)
    }

    @Test("percent with a space, rounded down, clamped")
    func percent() {
        #expect(ScreenFormat.percent(0.64) == "64 %")
        #expect(ScreenFormat.percent(0.999) == "99 %")
        #expect(ScreenFormat.percent(1) == "100 %")
        #expect(ScreenFormat.percent(-1) == "0 %")
        #expect(ScreenFormat.percent(.nan) == "0 %")
    }

    @Test("countdown m:ss, never negative")
    func countdown() {
        #expect(ScreenFormat.countdown(seconds: 102) == "1:42")
        #expect(ScreenFormat.countdown(seconds: 120) == "2:00")
        #expect(ScreenFormat.countdown(seconds: 5.2) == "0:06")
        #expect(ScreenFormat.countdown(seconds: -3) == "0:00")
    }

    @Test("time of day")
    func time() {
        let date = Date(timeIntervalSince1970: 21 * 3600 + 4 * 60)
        #expect(ScreenFormat.time(date, timeZone: TimeZone(identifier: "UTC")!) == "21:04")
    }
}

/// Without the app's catalog a text is its Italian key here: only what the code
/// itself writes is in English.
@Suite("English numbers")
struct EnglishFormatTests {
    private let us = Locale(identifier: "en_US")

    @Test("the decimal sign is the region's, the units are the same")
    func bytes() {
        #expect(ScreenFormat.bytes(1_800_000_000, in: .english, locale: us) == "1.8 GB")
        #expect(ScreenFormat.bytes(420_000_000, in: .english, locale: us) == "420 MB")
        #expect(ScreenFormat.bytes(1_800_000_000, in: .english, locale: Locale(identifier: "fr_FR")) == "1,8 GB")
        #expect([0, 1, 2].map { ScreenFormat.bytes($0, in: .english, locale: us) } == ["0 bytes", "1 byte", "2 bytes"])
        #expect(ScreenFormat.decimal(tenths: 14, in: .english, locale: us) == "1.4")
        #expect(ScreenFormat.decimal(hundredths: 45, in: .english, locale: us) == "0.45")
        #expect(ScreenFormat.decimal(hundredths: 120, in: .italian, locale: us) == "1,20")
    }

    @Test("no space before the percent sign")
    func percent() {
        #expect(ScreenFormat.percent(whole: 64, in: .english) == "64%")
    }

    @Test("the clock is the region's")
    func time() throws {
        let date = Date(timeIntervalSince1970: 21 * 3600 + 4 * 60)
        let utc = try #require(TimeZone(identifier: "UTC"))
        let american = ScreenFormat.time(date, timeZone: utc, in: .english, locale: us)
        #expect(american.hasPrefix("9:04") && american.hasSuffix("PM"))
        #expect(ScreenFormat.time(date, timeZone: utc, in: .english, locale: Locale(identifier: "en_GB")) == "21:04")
    }
}

@Suite("What is said later")
struct UnsaidTests {
    @Test("kept as what it is, said as a sentence")
    func kept() throws {
        let prefs = AppPreferences(store: InMemoryKeyValueStore())
        prefs.news = [.autoSendEnded(.timeUp), .oldQueueCleaned(1), .oldQueueCleaned(3)]
        #expect(prefs.news == [.autoSendEnded(.timeUp), .oldQueueCleaned(1), .oldQueueCleaned(3)])
        #expect(prefs.unsaid.first == "Invio automatico spento da solo: sono passate 18 ore da quando l'hai acceso.")
        #expect(prefs.unsaid.last == "Ho tolto dalla coda 3 video della galleria messi in automatico. Sono ancora nel telefono.")
    }

    @Test("a sentence kept by an older version is still said, first")
    func older() {
        let prefs = AppPreferences(store: InMemoryKeyValueStore())
        prefs.oldUnsaid = ["Invio automatico spento da solo: in regia è cambiata la serata."]
        prefs.news = [.oldQueueCleaned(1)]
        #expect(prefs.unsaid.count == 2)
        #expect(prefs.unsaid.first == "Invio automatico spento da solo: in regia è cambiata la serata.")
    }
}

@Suite("Transfer rows: every state and stop reason has Italian text and its colour")
struct TransferPresenterTests {
    @Test("queue states")
    func states() async throws {
        let seeds = try Seeds()
        let toPrepare = TransferPresenter.row(try await seeds.toPrepare())
        #expect(toPrepare.statusText == "In coda" && toPrepare.role == .neutral && toPrepare.progress == nil)
        #expect(toPrepare.sizeText == "1,8 GB")
        #expect(toPrepare.actions == [.remove])

        let preparing = TransferPresenter.row(try await seeds.preparing())
        #expect(preparing.statusText == "Preparo la copia da inviare…" && preparing.role == .sending)

        let queued = TransferPresenter.row(try await seeds.queued())
        #expect(queued.statusText == "In coda" && queued.role == .neutral)

        // 1.8 GB in 64 MiB parts = 27 parts; 17 confirmed = 17 × 64 MiB.
        let sendingItem = try await seeds.sending(confirmed: 17)
        let sending = TransferPresenter.row(sendingItem)
        let expected = Double(17 * Seeds.partSize) / 1_800_000_000
        #expect(sending.statusText == "In invio · " + ScreenFormat.percent(expected))
        #expect(sending.statusText == "In invio · 63 %")
        #expect(sending.role == .sending && sending.percent == "63 %")
        #expect(sending.line == "1,8 GB", "the ring and the percentage say the rest")
        #expect(sending.progress == expected && sending.ring == expected)

        let verifying = TransferPresenter.row(try await seeds.verifying())
        #expect(verifying.statusText == "In verifica sulla regia…")
        #expect(verifying.role == .verifying && verifying.ring == 1 && verifying.actions.isEmpty)
        #expect(verifying.percent == nil && verifying.line.hasSuffix("In verifica sulla regia…"))

        let deliveredItem = try await seeds.delivered()
        let delivered = TransferPresenter.row(deliveredItem)
        #expect(delivered.statusText.hasPrefix("Consegnato alla regia alle "))
        #expect(delivered.role == .delivered && delivered.progress == nil && delivered.ring == 1)
        #expect(delivered.line.contains(" · consegnato alle "))

        let already = TransferPresenter.row(try await seeds.delivered(already: true))
        #expect(already.statusText.hasPrefix("Già in regia: consegnato"))
        #expect(already.role == .delivered)

        let cancelled = TransferPresenter.row(try await seeds.cancelled())
        #expect(cancelled.statusText == "Annullato" && cancelled.role == .neutral)
    }

    @Test("a sending item with every part confirmed is «in verifica», blue")
    func verifyingPhase() async throws {
        let seeds = try Seeds()
        #expect(TransferPhase(try await seeds.verifying()) == .verifying)
        #expect(TransferPresenter.row(try await seeds.verifying()).role == .verifying)
    }

    @Test("every stop reason: a «Fermo» headline, advice, red, and «Togli»", arguments: StopReason.allCases)
    func stopReason(reason: StopReason) async throws {
        let seeds = try Seeds()
        let row = TransferPresenter.row(try await seeds.stopped(reason, eventID: "old-evening"))
        let stop = StopPresentation(reason)
        #expect(!stop.headline.isEmpty && !stop.advice.isEmpty)
        #expect(stop.advice.hasSuffix("."), "advice is a whole sentence")
        #expect(stop.actions.contains(.remove))
        #expect(stop.retriesByItself == reason.clearsByItself)
        #expect(row.advice == stop.advice)
        #expect(row.actions == stop.actions)
        if reason == .eventChanged {
            // Nothing is wrong with it: it waits for its own evening, grey.
            #expect(row.role == .neutral && !row.highlighted)
            #expect(row.statusText.hasPrefix("Aspetta la sua serata"))
            #expect(stop.actions == [.resendHere, .remove])
        } else {
            #expect(row.role == .stopped && row.highlighted)
            #expect(row.statusText.hasPrefix("Fermo: "))
            #expect(row.statusText == stop.headline && row.line.hasSuffix(stop.headline) && row.ring == 0)
        }
        // Waits that clear by themselves say so; the others say what to do.
        if reason.clearsByItself && reason != .eventChanged {
            #expect(stop.advice.contains("da solo") || stop.advice.contains("da sola"))
        }
        // Retry is offered only where it can change something.
        let noRetry: Set<StopReason> = [
            .noEventOpen, .notAssigned, .eventChanged, .fileTooLarge, .formatNotAllowed, .pairingLost,
            .serverIdentityChanged,
        ]
        #expect(stop.actions.contains(.retry) == !noRetry.contains(reason))
        #expect(TransferPresenter.row(try await seeds.stopped(reason)).role == (reason == .eventChanged ? .neutral : .stopped))
    }

    @Test("the mockup's stops say exactly what N5 says")
    func mockupStops() {
        #expect(StopPresentation(.notAssigned).headline == "Fermo: non sei nella serata")
        #expect(
            StopPresentation(.notAssigned).advice
                == "In regia devono premere «Aggiungi» su questo telefono. Riparte da solo.")
        #expect(StopPresentation(.regiaDiskFull).headline == "Fermo: la regia ha poco spazio")
        #expect(StopPresentation(.regiaDiskFull).actions == [.retry, .remove])
        #expect(
            StopPresentation(.eventChanged).advice
                == "È stato iniziato in un'altra serata. Riparte quando la riaprono, o mandalo in questa.")
    }

    @Test("a waiting video names its evening when the phone saw it")
    func eveningName() async throws {
        let seeds = try Seeds()
        let item = try await seeds.stopped(.eventChanged, eventID: "ev-18")
        #expect(TransferPresenter.row(item, eventNames: ["ev-18": "Mestre 18/12"]).statusText
            == "Aspetta la sua serata (Mestre 18/12)")
        #expect(TransferPresenter.row(item).statusText == "Aspetta la sua serata")
    }

    @Test("«refused» passes the regia's sentence on")
    func refusedMessage() async throws {
        let seeds = try Seeds()
        let item = try await seeds.stopped(.refused, message: "La regia è in manutenzione.")
        #expect(TransferPresenter.row(item).advice?.hasPrefix("La regia è in manutenzione.") == true)
    }

    @Test("«refused» with a code this build knows: our sentence, in the phone's language, not the saved one")
    func refusedCode() async throws {
        let seeds = try Seeds()
        let known = try await seeds.stopped(.refused, code: .validationError, message: "Detto dalla regia.")
        #expect(
            TransferPresenter.row(known).advice
                == "Richiesta non valida: aggiorna l'app. Premi Riprova; se si ripete, aggiorna l'app.")
        // A newer regia: its own sentence, as it came.
        let unknown = try await seeds.stopped(
            .refused, name: "B.MOV", code: .unknown("added_later"), message: "Detto dalla regia.")
        #expect(
            TransferPresenter.row(unknown).advice
                == "Detto dalla regia. Premi Riprova; se si ripete, aggiorna l'app.")
        // Neither: only what to do.
        let bare = try await seeds.stopped(.refused, name: "C.MOV", code: .unknown("added_later"))
        #expect(TransferPresenter.row(bare).advice == "Premi Riprova; se si ripete, aggiorna l'app.")
    }

    @Test("buttons only on rows that wait for a decision; elsewhere «Togli» stays small")
    func buttons() async throws {
        let seeds = try Seeds()
        for item in [
            try await seeds.toPrepare(), try await seeds.queued(), try await seeds.sending(confirmed: 3),
            try await seeds.delivered(),
        ] {
            let row = TransferPresenter.row(item)
            #expect(row.buttons.isEmpty && row.quietRemove, "\(row.statusText)")
        }
        let verifying = TransferPresenter.row(try await seeds.verifying())
        #expect(verifying.buttons.isEmpty && !verifying.quietRemove)
        let waiting = TransferPresenter.row(try await seeds.stopped(.eventChanged, eventID: "ev-18"))
        #expect(waiting.buttons == [.resendHere, .remove] && !waiting.quietRemove)
        for reason in StopReason.allCases where reason != .eventChanged {
            let row = TransferPresenter.row(try await seeds.stopped(reason))
            #expect(row.buttons == row.actions && row.buttons.contains(.remove) && !row.quietRemove, "\(reason)")
        }
    }

    @Test("action titles")
    func actions() {
        #expect(TransferAction.allCases.map(\.title) == ["Riprova", "Manda in questa serata", "Togli"])
    }

    @Test("evening mode line")
    func eveningLine() async throws {
        let seeds = try Seeds()
        #expect(TransferPresenter.eveningLine([]).text == "Nessun video da inviare")
        let sending = try await seeds.sending(size: 1_000_000_000, confirmed: 5)
        let verifying = try await seeds.verifying(size: 1_000_000_000)
        let line = TransferPresenter.eveningLine([sending, verifying])
        let fraction = (Double(5 * Seeds.partSize) + 1_000_000_000) / 2_000_000_000
        #expect(line.text == "2 video in invio · " + ScreenFormat.percent(fraction))
        #expect(line.progress == fraction)
        #expect(TransferPresenter.eveningLine([try await seeds.stopped(.regiaUnreachable)]).text
            == "1 video fermo: guarda Invii")
        #expect(TransferPresenter.eveningLine([try await seeds.queued()]).text == "1 video in coda")
        #expect(TransferPresenter.eveningLine([try await seeds.delivered()]).text == "Tutto consegnato")
    }

    @Test("every colour role is used by some state")
    func roles() async throws {
        let seeds = try Seeds()
        var used: Set<ColorRole> = []
        for item in [
            try await seeds.queued(), try await seeds.sending(confirmed: 1), try await seeds.verifying(),
            try await seeds.delivered(), try await seeds.stopped(.notAssigned),
        ] {
            used.insert(TransferPresenter.row(item).role)
        }
        #expect(used == Set(ColorRole.allCases))
    }
}
