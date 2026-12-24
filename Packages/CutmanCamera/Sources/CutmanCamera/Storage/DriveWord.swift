/// What to say of unplugging the drive: the only place that decides it.
public enum DriveWord: Sendable, Equatable {
    /// Whatever else is on the screen.
    case doNotUnplug
    case savedAndFree
    /// How a file stopped was said by itself: only that it is over.
    case free

    /// A file on a drive that was closed.
    public struct End: Sendable, Equatable {
        /// Why it stopped by itself; `nil` = it has everything.
        public var cause: SecondFile.StopCause?
        /// After its take: «do not unplug» was on the screen.
        public var isLate: Bool

        public init(_ cause: SecondFile.StopCause? = nil, isLate: Bool) {
            self.cause = cause
            self.isLate = isLate
        }
    }

    /// - Parameters:
    ///   - isClosing: a take is over, and its file is not.
    ///   - isInUse: a take opens its file there, or writes it.
    ///   - ends: since the last thing said, the oldest first.
    public static func now(isClosing: Bool, isInUse: Bool, ends: [End]) -> DriveWord? {
        if isClosing { return .doNotUnplug }
        // What is out needs no word, nor does what was there before.
        let ends = ends.suffix(while: { $0.cause != .disconnected })
        guard !isInUse, ends.contains(where: \.isLate) else { return nil }
        return ends.allSatisfy { $0.cause == nil } ? .savedAndFree : .free
    }
}

extension Array {
    /// The last elements, as long as they are so.
    fileprivate func suffix(while isSo: (Element) -> Bool) -> ArraySlice<Element> {
        self[(lastIndex { !isSo($0) }.map { $0 + 1 } ?? 0)...]
    }
}
