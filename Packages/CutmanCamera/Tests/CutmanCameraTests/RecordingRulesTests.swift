import Testing

@testable import CutmanCamera

struct RecordingRulesTests {
    private func run(_ events: [RecordingEvent]) -> (RecordingState, [RecordingEffect]) {
        var state = RecordingState.off
        var effects: [RecordingEffect] = []
        for event in events {
            let step = state.applying(event)
            state = step.state
            if step.effect != .none { effects.append(step.effect) }
        }
        return (state, effects)
    }

    @Test func recordAndStop() {
        let (state, effects) = run([.opened, .record, .started, .stop, .fileClosed])
        #expect(state == .ready)
        #expect(effects == [.startFile, .closeFile])
    }

    @Test func doubleTapsDoNothing() {
        let (state, effects) = run([.opened, .record, .record, .stop, .stop, .record])
        #expect(state == .closing(nil))
        #expect(effects == [.startFile, .closeFile])
    }

    @Test func aPhoneCallKeepsThePartAndResumesOnANewFile() {
        let (stopped, _) = run([.opened, .record, .interrupted(.phoneCall), .fileClosed])
        #expect(stopped == .interrupted(.phoneCall))
        let (state, effects) = run([.opened, .record, .interrupted(.phoneCall), .fileClosed, .record, .started])
        #expect(state == .recording)
        #expect(effects == [.startFile, .closeFile, .startFile])
    }

    @Test(arguments: [RecordingEvent.closedScreen, .failed(.cameraFailed), .interrupted(.heat)])
    func whateverEndsARecordingClosesTheFile(_ event: RecordingEvent) {
        #expect(run([.opened, .record, event]).1 == [.startFile, .closeFile])
    }

    /// The clock starts with the file, not with the tap.
    @Test func openingIsNotRecording() {
        #expect(run([.opened, .record]).0 == .opening)
        #expect(run([.opened, .record, .startFailed]).0 == .ready)
        #expect(run([.opened, .record, .stop, .started]).0 == .closing(nil), "stopped before it was open")
        #expect(run([.opened, .started]).0 == .ready)
    }

    @Test func deniedThenAllowed() {
        #expect(run([.failed(.cameraDenied)]).0 == .unavailable(.cameraDenied))
        #expect(run([.failed(.cameraDenied), .record]).0 == .unavailable(.cameraDenied))
        #expect(run([.failed(.cameraDenied), .opened]).0 == .ready)
    }

    @Test func space() {
        let minute: Int64 = 200_000_000
        func budget(_ minutes: Int64, gallery: Bool = true) -> SpaceBudget {
            SpaceBudget(
                freeBytes: SpaceBudget.reserve + minute * minutes * (gallery ? 3 : 2), bytesPerMinute: minute,
                galleryCopy: gallery)
        }
        #expect(budget(60).level() == .enough)
        #expect(budget(60, gallery: false).minutesLeft() == 60)
        #expect(budget(8).level() == .warning(minutes: 8))
        #expect(budget(1).level() == .stop)
        // 30 minutes already written still need their two copies.
        #expect(budget(60).minutesLeft(pendingBytes: minute * 30) == 40)
        #expect(SpaceBudget(freeBytes: 0, bytesPerMinute: minute, galleryCopy: true).level() == .stop)
    }
}
