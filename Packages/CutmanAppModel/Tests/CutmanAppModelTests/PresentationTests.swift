import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

@Suite("Italian numbers")
struct ItalianFormatTests {
    static let byteCases: [(Int64, String)] = [
        (0, "0 byte"), (1, "1 byte"), (999, "999 byte"), (1_000, "1 kB"), (420_000_000, "420 MB"),
        (999_999_999, "999 MB"), (1_000_000_000, "1 GB"), (1_800_000_000, "1,8 GB"), (1_899_999_999, "1,8 GB"),
        (12_500_000_000, "12 GB"), (3_200_000_000, "3,2 GB"), (-5, "0 byte"),
    ]

    @Test("bytes like the Files app, never rounded up", arguments: Self.byteCases)
    func bytes(count: Int64, expected: String) {
        #expect(ItalianFormat.bytes(count) == expected)
    }

    @Test("percent with a space, rounded down, clamped")
    func percent() {
        #expect(ItalianFormat.percent(0.64) == "64 %")
        #expect(ItalianFormat.percent(0.999) == "99 %")
        #expect(ItalianFormat.percent(1) == "100 %")
        #expect(ItalianFormat.percent(-1) == "0 %")
        #expect(ItalianFormat.percent(.nan) == "0 %")
    }

    @Test("countdown m:ss, never negative")
    func countdown() {
        #expect(ItalianFormat.countdown(seconds: 102) == "1:42")
        #expect(ItalianFormat.countdown(seconds: 120) == "2:00")
        #expect(ItalianFormat.countdown(seconds: 5.2) == "0:06")
        #expect(ItalianFormat.countdown(seconds: -3) == "0:00")
    }

    @Test("time of day")
    func time() {
        let date = Date(timeIntervalSince1970: 21 * 3600 + 4 * 60)
        #expect(ItalianFormat.time(date, timeZone: TimeZone(identifier: "UTC")!) == "21:04")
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
        #expect(sending.statusText == "In invio · " + ItalianFormat.percent(expected))
        #expect(sending.statusText == "In invio · 63 %")
        #expect(sending.role == .sending && sending.progressRole == .sending)
        #expect(sending.progress == expected)

        let verifying = TransferPresenter.row(try await seeds.verifying())
        #expect(verifying.statusText == "In verifica sulla regia…")
        #expect(verifying.role == .verifying && verifying.progress == 1 && verifying.actions.isEmpty)

        let deliveredItem = try await seeds.delivered()
        let delivered = TransferPresenter.row(deliveredItem)
        #expect(delivered.statusText.hasPrefix("Consegnato alla regia alle "))
        #expect(delivered.role == .delivered && delivered.progress == nil)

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
        #expect(TransferPresenter.badge(try await seeds.verifying()).role == .verifying)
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
            #expect(row.statusText == stop.headline)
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
        #expect(TransferPresenter.badge(try await seeds.stopped(reason)).role == (reason == .eventChanged ? .neutral : .stopped))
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

    @Test("grid badges")
    func badges() async throws {
        let seeds = try Seeds()
        #expect(TransferPresenter.badge(try await seeds.delivered()) == VideoBadge(text: "✓", role: .delivered, accessibilityText: "consegnato"))
        #expect(TransferPresenter.badge(try await seeds.queued()).text == "in coda")
        #expect(TransferPresenter.badge(try await seeds.sending(confirmed: 17)).text == "63 %")
        #expect(TransferPresenter.badge(try await seeds.sending(confirmed: 17)).role == .sending)
        #expect(TransferPresenter.badge(try await seeds.stopped(.notAssigned)).text == "fermo")
    }

    @Test("summary pill: counts, and the colour of the worst")
    func summary() async throws {
        let seeds = try Seeds()
        #expect(pill(TransferPresenter.summary([])) == "Nessun video|neutral")
        let a = try await seeds.sending(confirmed: 3)
        let b = try await seeds.verifying()
        let c = try await seeds.queued()
        let d = try await seeds.delivered()
        let e = try await seeds.delivered()
        let f = try await seeds.delivered()
        #expect(pill(TransferPresenter.summary([a, b, c, d, e, f])) == "2 in invio · 1 in coda · 3 consegnati|sending")
        #expect(pill(TransferPresenter.summary([d])) == "1 consegnato|delivered")
        let stop = try await seeds.stopped(.notAssigned)
        let wait = try await seeds.stopped(.eventChanged, eventID: "old")
        #expect(pill(TransferPresenter.summary([stop, wait])) == "1 fermo · 1 in attesa della serata|stopped")
        #expect(pill(TransferPresenter.summary([wait, c])) == "1 in coda · 1 in attesa della serata|neutral")
    }

    private func pill(_ summary: (text: String, role: ColorRole)) -> String {
        summary.text + "|" + summary.role.rawValue
    }

    @Test("evening mode line")
    func eveningLine() async throws {
        let seeds = try Seeds()
        #expect(TransferPresenter.eveningLine([]).text == "Nessun video da inviare")
        let sending = try await seeds.sending(size: 1_000_000_000, confirmed: 5)
        let verifying = try await seeds.verifying(size: 1_000_000_000)
        let line = TransferPresenter.eveningLine([sending, verifying])
        let fraction = (Double(5 * Seeds.partSize) + 1_000_000_000) / 2_000_000_000
        #expect(line.text == "2 video in invio · " + ItalianFormat.percent(fraction))
        #expect(line.progress == fraction)
        #expect(TransferPresenter.eveningLine([try await seeds.stopped(.regiaUnreachable)]).text
            == "1 video fermo: guarda Trasferimenti")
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
