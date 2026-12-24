/// How long the chosen drive lasts, for the screen. `minutesLeft` is about the
/// end of the take: a full drive ends its own file only.
extension CameraController {
    /// With the files of the take that runs, or of the next one; `nil` =
    /// nothing goes to a drive, or iOS does not know its space.
    public var driveMinutesLeft: Int? {
        let plan = state.isRunning ? storage.takePlan ?? nextPlan : nextPlan
        guard let left = plan.driveSpace(of: storage.drive, rates: rates)?.minutesLeft(), left.isFinite else {
            return nil
        }
        return Int(left)
    }
}
