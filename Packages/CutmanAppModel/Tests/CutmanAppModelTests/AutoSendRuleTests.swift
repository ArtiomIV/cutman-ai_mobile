import CutmanProtocol
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

/// «Invio automatico» from zero at every switch-on, for one evening only.
@MainActor
@Suite("Invio automatico: the rule", .serialized, .timeLimit(.minutes(1)))
struct AutoSendRuleTests {
    /// 21:00 of the evening.
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A phone, its library, its clock and what survives a relaunch.
    @MainActor
    private struct Phone {
        var h: Harness
        let clock: TestClock

        init(paired: Bool = true, at start: Date) throws {
            h = try Harness(access: .full)
            let clock = TestClock(start)
            self.clock = clock
            h.now = { clock.now }
            if paired { try h.savePairing() }
            h.prefs.usesRegia = true
        }

        /// The app launched (again): only the store, the library and the
        /// preferences are the same.
        func launch() async -> AppModel {
            let model = h.model()
            await model.start(loop: false)
            return model
        }

        /// Filmed with the iPhone's Camera, now; the app hears of it if it looks.
        func film(_ id: String, heard: Bool = true) {
            let new = video(id, at: clock.now)
            h.videos.save(new)
            if heard { h.videos.record(new) }
            clock.advance(60)
        }

        func video(_ id: String, at date: Date) -> NewTransfer {
            NewTransfer(
                recordingID: "pk1-" + id, assetID: id, originalName: "IMG_\(id).MOV", creationDate: date,
                expectedSize: 10, automatic: true)
        }

        func queue() async throws -> Set<String> {
            Set(try await h.seeds.store.items().filter { $0.state != .cancelled }.map(\.recordingID))
        }
    }

    private func evening(_ id: String?) -> Result<MeOut, MobileAPIError> {
        .success(
            MeOut(
                deviceID: "DEV1", deviceName: "iPhone", label: "CAM2", assigned: true,
                event: id.map { EventRef(eventID: $0, name: "Serata \($0)") }))
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(120)) }

    // MARK: - On, off, on

    @Test("on, film A, off, film B, on, film C: A and C, never B; nor after a relaunch, a wake, a return in front")
    func onOffOn() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        phone.film("before")
        await model.setAutoSend(true)
        #expect(model.toast.current?.text == "Invio automatico acceso: partono solo i video registrati da adesso.")
        phone.clock.advance(1)
        phone.film("A", heard: false)  // the watcher did not bring it yet
        await model.setAutoSend(false)
        #expect(model.autoSendSince == nil)
        #expect(model.toast.current?.text == "Invio automatico spento. Finisco il video già in coda.")
        phone.clock.advance(1)
        phone.film("B")
        await model.setAutoSend(true)
        phone.clock.advance(1)
        phone.film("C")
        try await settle()
        #expect(try await phone.queue() == ["pk1-A", "pk1-C"])
        model.stop()

        // Killed, and launched again.
        let again = await phone.launch()
        await again.catchUpRecordings()
        #expect(try await phone.queue() == ["pk1-A", "pk1-C"])
        // iOS wakes it.
        again.setActive(false)
        await again.backgroundWake()
        #expect(try await phone.queue() == ["pk1-A", "pk1-C"])
        // Back in front.
        again.setActive(true)
        try await settle()
        #expect(try await phone.queue() == ["pk1-A", "pk1-C"])
        again.stop()
    }

    @Test("filmed while off: never, not even with the switch still off at the next launch")
    func offStaysOff() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        await model.setAutoSend(true)
        phone.clock.advance(1)
        await model.setAutoSend(false)
        #expect(model.toast.current?.text == "Invio automatico spento.")
        phone.clock.advance(1)
        phone.film("B")
        model.stop()
        let again = await phone.launch()
        await again.catchUpRecordings()
        #expect(try await phone.queue().isEmpty)
        // Picked by hand it goes.
        phone.h.videos.add("B", name: "IMG_B.MOV")
        await again.addPicked(["B"])
        #expect(try await phone.queue() == ["pk1-B"])
        #expect(again.automaticVideos.isEmpty)
    }

    @Test("off then on in the same second: what was filmed before is still in, nothing else")
    func sameSecond() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        await model.setAutoSend(true)
        phone.clock.advance(1)
        phone.film("A", heard: false)
        await model.setAutoSend(false)
        phone.clock.advance(0.2)
        let between = phone.video("B", at: phone.clock.now)
        phone.clock.advance(0.2)
        await model.setAutoSend(true)
        #expect(model.autoSendSince == phone.clock.now)
        phone.h.videos.save(between)
        phone.h.videos.record(between)
        phone.clock.advance(0.2)
        phone.film("C")
        try await settle()
        await model.catchUpRecordings()
        #expect(try await phone.queue() == ["pk1-A", "pk1-C"])
    }

    @Test("off and on again while the last look is still queueing: the second switch-on stays, both videos are in")
    func onDuringTheLastLook() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        await model.setAutoSend(true)
        phone.clock.advance(1)
        phone.film("A", heard: false)
        let gate = TestGate()
        await phone.h.engine.set(enqueueGate: gate)
        let off = Task { await model.setAutoSend(false) }
        while await !gate.reached { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.autoSendSince == nil, "the switch is off at once")
        await model.setAutoSend(true)
        let since = try #require(model.autoSendSince)
        await gate.open()
        await off.value
        #expect(model.autoSendSince == since)
        #expect(model.toast.current?.text.contains("spento") == false)
        phone.clock.advance(1)
        phone.film("C")
        try await settle()
        #expect(try await phone.queue() == ["pk1-A", "pk1-C"])
    }

    @Test("on while already on changes nothing: the instant does not move")
    func onTwice() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        await model.setAutoSend(true)
        phone.clock.advance(600)
        await model.setAutoSend(true)
        #expect(model.autoSendSince == start)
        #expect(phone.h.prefs.autoSend?.session?.since == start)
    }

    @Test("off while a video is being queued: it goes in; one the watcher brings after the off, filmed after it, does not")
    func watcherRacesWithTheOff() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        await model.setAutoSend(true)
        phone.clock.advance(1)
        let gate = TestGate()
        await phone.h.engine.set(enqueueGate: gate)
        phone.film("A")
        while await !gate.reached { try await Task.sleep(for: .milliseconds(5)) }
        let off = Task { await model.setAutoSend(false) }
        while model.autoSendSince != nil { try await Task.sleep(for: .milliseconds(5)) }
        phone.clock.advance(1)
        phone.film("B")
        await gate.open()
        await off.value
        try await settle()
        await model.catchUpRecordings()
        #expect(try await phone.queue() == ["pk1-A"])
    }

    @Test("killed while on: what was filmed meanwhile is found, from the same instant")
    func killedWhileOn() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        await model.setAutoSend(true)
        model.stop()
        phone.clock.advance(5)
        phone.film("A", heard: false)
        let again = await phone.launch()
        #expect(again.autoSendSince == start)
        #expect(await again.catchUpRecordings() == 1)
    }

    @Test("killed right after the off: the last look is done at the next launch, for that time only")
    func killedDuringTheOff() async throws {
        let phone = try Phone(at: start)
        phone.h.prefs.autoSend = AutoSendState(
            closing: [AutoSendWindow(since: start, until: start.addingTimeInterval(100), eventID: nil)])
        phone.clock.advance(10)
        phone.film("A", heard: false)
        phone.clock.advance(100)
        phone.film("B", heard: false)
        let model = await phone.launch()
        #expect(model.autoSendSince == nil)
        #expect(await model.catchUpRecordings() == 1)
        #expect(try await phone.queue() == ["pk1-A"])
        #expect(phone.h.prefs.autoSend == AutoSendState())
    }

    @Test("off: the rows waiting and the one half sent stay as they are, and go on; only those are counted")
    func offFinishesTheQueue() async throws {
        let phone = try Phone(at: start)
        phone.h.prefs.oldQueueCleanup = OldQueueCleanup(found: 0, isDone: true)
        phone.h.leaveAutoSendOn(since: start)
        let seeds = phone.h.seeds
        let going = [
            try await seeds.toPrepare(automatic: true), try await seeds.preparing(automatic: true),
            try await seeds.queued(automatic: true), try await seeds.sending(confirmed: 3, automatic: true),
            try await seeds.stopped(.regiaUnreachable, automatic: true),
        ]
        _ = try await seeds.delivered()
        _ = try await seeds.stopped(.originalInICloud, automatic: true)
        let model = await phone.launch()
        let before = try await seeds.store.items()
        await model.setAutoSend(false)
        #expect(model.toast.current?.text == "Invio automatico spento. Finisco i 5 video già in coda.")
        #expect(try await seeds.store.items() == before)
        let calls = await phone.h.engine.calls
        #expect(!calls.contains("cancel") && !calls.contains("cancelOnPhone") && !calls.contains("shutdown"), "\(calls)")
        // The queue still runs, and delivers them.
        model.setActive(false)
        await model.backgroundWake()
        #expect(await phone.h.engine.calls.contains("runOnce"))
        let sending = try #require(going.first { $0.state == .sending })
        #expect(try await seeds.store.update(sending.id, event: .delivered).state == .delivered)
        model.stop()
    }

    // MARK: - Its end

    @Test("another evening at the regia: off by itself, the videos filmed since are not queued, said once")
    func anotherEvening() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        await model.setAutoSend(true)
        #expect(phone.h.prefs.autoSend?.session?.eventID == "ev-19")
        phone.clock.advance(3600)
        phone.film("A", heard: false)
        await model.catchUpRecordings()
        model.setActive(false)
        // The next day, in another hall, after 13 hours; a private video in between.
        phone.clock.advance(12 * 3600)
        phone.film("private", heard: false)
        phone.h.regia.set(me: evening("ev-20"))
        await model.backgroundWake()
        defer { model.stop() }
        #expect(model.autoSendSince == nil)
        #expect(try await phone.queue() == ["pk1-A"], "the pass that turns it off queues nothing; A goes on")
        #expect(model.autoSendDetail == "Si è spento da solo: in regia è cambiata la serata. Se ti serve, riaccendilo.")
        let message = "Invio automatico spento da solo: in regia è cambiata la serata."
        #expect(phone.h.prefs.unsaid == [message], "nobody was looking")
        model.setActive(true)
        #expect(phone.h.prefs.unsaid.isEmpty)
        for _ in 0..<800 where model.toast.current?.text != message { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.toast.current?.text == message)
        // On again: from zero, in the new evening.
        await model.setAutoSend(true)
        #expect(model.autoSendDetail.contains("Non chiudere l'app"))
        #expect(await model.catchUpRecordings() == 0)
    }

    @Test("the watcher asks the evening too, when the regia was not asked for a while")
    func watcherAsksTheEvening() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        await model.setAutoSend(true)
        phone.h.regia.set(me: evening("ev-20"))
        phone.clock.advance(120)
        phone.film("private")
        try await settle()
        #expect(model.autoSendSince == nil)
        #expect(try await phone.queue().isEmpty)
    }

    @Test("18 hours: off by itself at launch, at a wake, in front; nothing queued")
    func eighteenHours() async throws {
        for way in ["launch", "wake", "front"] {
            let phone = try Phone(paired: way != "front", at: start)
            var model = await phone.launch()
            await model.setAutoSend(true)
            phone.clock.advance(17 * 3600)
            phone.film("late", heard: false)
            phone.clock.advance(3600)
            model.setActive(false)
            switch way {
            case "launch":
                model.stop()
                model = await phone.launch()
                await model.catchUpRecordings()
            case "wake":
                await model.backgroundWake()
            default:
                model.setActive(true)
                try await settle()
            }
            #expect(model.autoSendSince == nil, "\(way)")
            #expect(try await phone.queue().isEmpty, "\(way)")
            #expect(phone.h.prefs.autoSend == AutoSendState(ended: .timeUp), "\(way)")
            if way == "launch" {
                #expect(
                    model.toast.current?.text
                        == "Invio automatico spento da solo: sono passate 18 ore da quando l'hai acceso.")
            }
            model.stop()
        }
    }

    @Test("just under 18 hours, the same evening, no evening open, the regia silent: still on")
    func stillOn() async throws {
        for answer in [evening("ev-19"), evening(nil), .failure(.transport(.timedOut))] {
            let phone = try Phone(at: start)
            let model = await phone.launch()
            await model.setAutoSend(true)
            phone.h.regia.set(me: answer)
            phone.clock.advance(17.9 * 3600)
            phone.film("A", heard: false)
            #expect(await model.catchUpRecordings() == 1)
            #expect(model.autoSendSince == start)
        }
    }

    @Test("turned on before the regia said its evening: the first one it says is taken, the next one ends it")
    func eveningLearntLater() async throws {
        let phone = try Phone(at: start)
        let model = AppModel(dependencies: phone.h.dependencies(me: .failure(.transport(.timedOut))))
        await model.start(loop: false)
        await model.setAutoSend(true)
        #expect(phone.h.prefs.autoSend?.session != nil && phone.h.prefs.autoSend?.session?.eventID == nil)
        phone.h.regia.set(me: evening("ev-19"))
        await model.refresh()
        #expect(phone.h.prefs.autoSend?.session?.eventID == "ev-19")
        phone.h.regia.set(me: evening("ev-20"))
        await model.refresh()
        #expect(model.autoSendSince == nil)
    }

    @Test("the regia that never answers holds a wake a few seconds, then the recording is queued")
    func silentRegiaDoesNotHoldTheWake() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        await model.setAutoSend(true)
        phone.clock.advance(60)
        phone.film("A", heard: false)
        let gate = TestGate()
        phone.h.regia.set(meGate: gate)
        let clock = ContinuousClock()
        let took = await clock.measure { _ = await model.catchUpRecordings() }
        #expect(took < .seconds(10))
        #expect(try await phone.queue() == ["pk1-A"])
        await gate.open()
    }

    // MARK: - «Togli dalla coda»

    @Test("«Togli dalla coda»: every automatic gallery video not delivered, never the camera's nor the picked ones")
    func removeAutomatic() async throws {
        let phone = try Phone(at: start)
        phone.h.prefs.oldQueueCleanup = OldQueueCleanup(found: 0, isDone: true)
        let seeds = phone.h.seeds
        let gone = [
            try await seeds.toPrepare(automatic: true), try await seeds.preparing(automatic: true),
            try await seeds.queued(automatic: true), try await seeds.sending(confirmed: 2, automatic: true),
            try await seeds.stopped(.regiaUnreachable, automatic: true),
            try await seeds.stopped(.originalInICloud, automatic: true),
        ]
        _ = try await seeds.camera()
        _ = try await seeds.queued()
        let delivered = try await seeds.delivered()
        let model = await phone.launch()
        #expect(model.automaticVideos.count == 6)
        model.askToRemoveAutomatic()
        let question = try #require(model.pendingAutomaticRemoval)
        #expect(question.text == "Togliere dalla coda i 6 video messi in automatico?")
        // One more arrives while the question is on screen: not among the 6.
        let late = try await seeds.toPrepare(automatic: true)
        await model.reloadItems()
        await model.removeAutomatic(question)
        #expect(
            model.toast.current?.text
                == "Tolti dalla coda 6 video: sono ancora nella galleria del telefono.")
        #expect(model.items.count == 4 && model.busy.isEmpty)
        #expect(model.items.contains { $0.id == delivered.id } && model.items.contains { $0.id == late.id })
        #expect(phone.h.prefs.dismissedRecordings == Set(gone.map(\.recordingID)))
        // The upload the regia holds is cancelled there when it answers.
        let uploadID = try #require(gone[3].uploadID)
        #expect(phone.h.prefs.pendingCancels.map(\.uploadID) == [uploadID])
        // They do not come back by themselves; picked by hand they do.
        await model.setAutoSend(true)
        for row in gone {
            phone.h.videos.save(phone.video(String(row.recordingID.dropFirst(4)), at: phone.clock.now))
        }
        #expect(await model.catchUpRecordings() == 0)
        let id = String(gone[0].recordingID.dropFirst(4))
        phone.h.videos.add(id, name: "IMG.MOV")
        await model.addPicked([id])
        #expect(model.items.count == 5)
    }

    @Test("a silent regia is asked once, not once per video; one it already had is said")
    func removeAutomaticSilentRegia() async throws {
        let phone = try Phone(at: start)
        phone.h.prefs.oldQueueCleanup = OldQueueCleanup(found: 0, isDone: true)
        for _ in 0..<3 { _ = try await phone.h.seeds.sending(confirmed: 1, automatic: true) }
        let model = await phone.launch()
        model.askToRemoveAutomatic()
        await model.removeAutomatic(try #require(model.pendingAutomaticRemoval))
        let calls = await phone.h.engine.calls
        #expect(calls.filter { $0 == "cancel" }.count == 1 && calls.filter { $0 == "cancelOnPhone" }.count == 2)
        #expect(phone.h.prefs.pendingCancels.count == 3)

        _ = try await phone.h.seeds.sending(confirmed: 1, automatic: true)
        await phone.h.engine.set(cancelRegia: .alreadyDelivered)
        await model.reloadItems()
        model.askToRemoveAutomatic()
        #expect(model.pendingAutomaticRemoval?.text == "Togliere dalla coda il video messo in automatico?")
        await model.removeAutomatic(try #require(model.pendingAutomaticRemoval))
        #expect(model.toast.current?.text == "1 era già arrivato in regia.")
    }

    @Test("an automatic video then picked by hand is the user's: «Togli dalla coda» leaves it")
    func pickedAfterAutomatic() async throws {
        let phone = try Phone(at: start)
        let model = await phone.launch()
        await model.setAutoSend(true)
        phone.clock.advance(1)
        phone.film("A", heard: false)
        await model.catchUpRecordings()
        #expect(model.automaticVideos.count == 1)
        phone.h.videos.add("A", name: "IMG_A.MOV")
        await model.addPicked(["A"])
        #expect(model.automaticVideos.isEmpty && model.items.count == 1)
    }

    // MARK: - The queue of the older version

    @Test("the older version's queue: cleaned before anything resumes, in front and at a background wake, date or not")
    func oldQueue() async throws {
        for (dated, wake) in [(true, false), (true, true), (false, false), (false, true)] {
            let phone = try Phone(at: start)
            let seeds = phone.h.seeds
            // A real old install: bare date, no evening, no marker.
            if dated { phone.h.prefs.oldAutoSendSince = start.addingTimeInterval(-5 * 86400) }
            for reason in [StopReason.noEventOpen, .regiaUnreachable, .originalInICloud] {
                _ = try await seeds.stopped(reason, automatic: true)
            }
            _ = try await seeds.toPrepare(automatic: true)
            _ = try await seeds.preparing(automatic: true)
            _ = try await seeds.queued(automatic: true)
            let sending = try await seeds.sending(confirmed: 2, automatic: true)
            let camera = try await seeds.camera()
            let picked = try await seeds.sending(confirmed: 1)
            let delivered = try await seeds.delivered(automatic: true)
            phone.h.videos.save(phone.video("old", at: start.addingTimeInterval(-86400)))

            let model = phone.h.model()
            #expect(model.autoSendSince == nil, "a date with no evening is off")
            if wake {
                model.setActive(false)
                await model.backgroundWake()
            } else {
                await model.start(loop: false)
            }
            let context: Comment = "date \(dated), wake \(wake)"
            #expect(Set(try await seeds.store.items().map(\.id)) == [camera.id, picked.id, delivered.id], context)
            let calls = await phone.h.engine.calls
            let started = try #require(calls.firstIndex(of: "start"))
            #expect(Array(calls[..<started]) == Array(repeating: "cancelOnPhone", count: 7), context)
            #expect(!calls[started...].contains("cancelOnPhone") && !calls.contains("enqueue"), context)
            // Told to the regia at its first answer, in this same launch.
            #expect(phone.h.regia.cancelCalls == [try #require(sending.uploadID)], context)
            let message = "Ho tolto dalla coda 7 video della galleria messi in automatico. Sono ancora nel telefono."
            if wake {
                #expect(phone.h.prefs.unsaid == [message], context)
                model.setActive(true)
            }
            #expect(model.toast.current?.text == message, context)
            #expect(model.autoSendDetail.contains("Si è spento da solo") == dated, context)
            model.stop()

            // The second launch does nothing and says nothing.
            let later = try await seeds.queued(automatic: true)
            let again = await phone.launch()
            #expect(try await seeds.store.item(later.id) != nil, context)
            #expect(again.toast.current == nil, context)
        }
    }

    @Test("killed halfway: it finishes at the next launch, before the queue starts, and tells the whole number")
    func oldQueueKilledHalfway() async throws {
        let phone = try Phone(at: start)
        let seeds = phone.h.seeds
        // As a kill leaves it: 5 found, 2 gone, one cancelled but still there.
        phone.h.prefs.oldQueueCleanup = OldQueueCleanup(found: 5, isDone: false)
        phone.h.prefs.oldAutoSendSince = start
        let half = try await seeds.sending(confirmed: 1, automatic: true)
        _ = try await OfflineEngine(store: seeds.store, staging: phone.h.staging).cancel(half.id)
        _ = try await seeds.queued(automatic: true)
        _ = try await seeds.stopped(.noEventOpen, automatic: true)
        let model = await phone.launch()
        #expect(model.items.isEmpty)
        #expect(try await seeds.store.items().isEmpty)
        let calls = await phone.h.engine.calls
        #expect(Array(calls.prefix(3)) == ["cancelOnPhone", "cancelOnPhone", "start"], "\(calls)")
        #expect(model.toast.current?.text.contains("5 video") == true)
        #expect(phone.h.prefs.oldQueueCleanup?.isDone == true && phone.h.prefs.oldAutoSendSince == nil)
    }

    @Test("a fresh install writes the marker and says nothing; not paired, the old queue is cleaned all the same")
    func freshAndUnpaired() async throws {
        let fresh = try Phone(paired: false, at: start)
        let model = await fresh.launch()
        #expect(fresh.h.prefs.oldQueueCleanup == OldQueueCleanup(found: 0, isDone: true))
        #expect(model.toast.current == nil && model.autoSendDetail.hasPrefix("I video nuovi restano in galleria"))

        let unpaired = try Phone(paired: false, at: start)
        _ = try await unpaired.h.seeds.queued(automatic: true)
        let other = await unpaired.launch()
        #expect(other.items.isEmpty)
        #expect(
            other.toast.current?.text
                == "Ho tolto dalla coda 1 video della galleria messo in automatico. È ancora nel telefono.")
    }

    @Test("the Keychain still locked at launch: nothing runs, the cleaning comes with the regia, before the queue starts")
    func oldQueueKeychainLocked() async throws {
        let secrets = FlakySecrets()
        var h = try Harness(secrets: secrets)
        let start = start
        h.now = { start }
        try h.savePairing()
        let row = try await h.seeds.sending(confirmed: 1, automatic: true)
        secrets.failReads = true
        let model = h.model()
        await model.start(loop: false)
        #expect(await h.engine.calls.isEmpty)
        #expect(h.prefs.oldQueueCleanup == nil)
        secrets.failReads = false
        await model.refresh()
        let calls = await h.engine.calls
        #expect(Array(calls.prefix(2)) == ["cancelOnPhone", "start"], "\(calls)")
        #expect(h.regia.cancelCalls == [try #require(row.uploadID)])
    }
}

/// What is said once is not lost under another message.
@MainActor
@Suite("Toast: announcements")
struct AnnouncementTests {
    @Test("an announcement covered at once comes back after the message that covered it")
    func comesBack() async throws {
        let toast = ToastCenter()
        toast.announce("prima")
        toast.announce("seconda")
        #expect(toast.current?.text == "prima")
        toast.show("Nuovo video in coda", .done)
        #expect(toast.current?.text == "Nuovo video in coda")
        for text in ["prima", "seconda"] {
            for _ in 0..<800 where toast.current?.text != text { try await Task.sleep(for: .milliseconds(10)) }
            #expect(toast.current?.text == text)
        }
    }
}
