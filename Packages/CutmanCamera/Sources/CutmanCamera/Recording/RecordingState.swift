import Foundation

public enum InterruptionCause: String, Sendable, Equatable {
    case phoneCall, otherApp, background, heat, noSpace, failure
}

public enum UnavailableCause: String, Sendable, Equatable {
    case cameraDenied, noCamera, cameraFailed
}

/// The camera, as the screen shows it.
public enum RecordingState: Sendable, Equatable {
    /// Closed, or being turned on.
    case off
    case ready
    /// The file is being opened: nothing is recorded yet.
    case opening
    case recording
    /// The file is being closed; `nil` = the operator pressed stop.
    case closing(InterruptionCause?)
    /// Stopped by something else: «Riprendi» starts a new file.
    case interrupted(InterruptionCause)
    case unavailable(UnavailableCause)
}

public enum RecordingEvent: Sendable, Equatable {
    case opened
    case closedScreen
    case record
    case stop
    case interrupted(InterruptionCause)
    /// The camera writes.
    case started
    case fileClosed
    /// The file or the encoder could not be opened: nothing was recorded.
    case startFailed
    case failed(UnavailableCause)
    /// The session died with nothing being written: it is being started again.
    case lost
}

public enum RecordingEffect: Sendable, Equatable {
    case none
    case startFile
    case closeFile
}

extension RecordingState {
    /// The next state and what to do. An event that makes no sense in this
    /// state changes nothing (a double tap, a late notification).
    public func applying(_ event: RecordingEvent) -> (state: RecordingState, effect: RecordingEffect) {
        switch (self, event) {
        case (.off, .opened), (.unavailable, .opened): (.ready, .none)
        case (.ready, .record), (.interrupted, .record): (.opening, .startFile)
        case (.opening, .started): (.recording, .none)
        case (.opening, .startFailed): (.ready, .none)
        case (.opening, .stop), (.recording, .stop): (.closing(nil), .closeFile)
        case (.opening, .interrupted(let cause)), (.recording, .interrupted(let cause)): (.closing(cause), .closeFile)
        // The file must be closed first, also when the screen goes away.
        case (.opening, .closedScreen), (.recording, .closedScreen): (.closing(.background), .closeFile)
        case (.opening, .failed), (.recording, .failed): (.closing(.failure), .closeFile)
        case (.closing(nil), .interrupted(let cause)): (.closing(cause), .none)
        case (.closing(nil), .fileClosed): (.ready, .none)
        case (.closing(let cause?), .fileClosed): (.interrupted(cause), .none)
        case (.ready, .interrupted(let cause)): (.interrupted(cause), .none)
        case (.interrupted, .opened): (.ready, .none)
        case (.ready, .closedScreen), (.interrupted, .closedScreen), (.unavailable, .closedScreen): (.off, .none)
        case (.ready, .lost), (.interrupted, .lost), (.unavailable, .lost): (.off, .none)
        case (.off, .failed(let cause)), (.ready, .failed(let cause)), (.interrupted, .failed(let cause)):
            (.unavailable(cause), .none)
        default: (self, .none)
        }
    }
}
