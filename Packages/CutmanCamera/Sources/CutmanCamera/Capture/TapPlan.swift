import Foundation

/// What a tap or a long press on the picture may touch. What the operator
/// fixed in the PRO panel stays fixed: the tap moves only the rest.
struct TapPlan: Equatable {
    enum Focus: Equatable {
        /// Fixed by hand: neither the point nor the mode, or it would start.
        case stays
        /// On the point once, then still: the padlock.
        case once
        case follows
    }

    enum Exposure: Equatable {
        /// The app drives it (`ExposureServo`): the mode of iOS is not
        /// touched. `holds` = the values stay, once the point is metered.
        case servo(holds: Bool)
        case once
        case follows
    }

    var focus: Focus
    var exposure: Exposure

    init(isFocusFixed: Bool, hasServo: Bool, locked: Bool) {
        focus = isFocusFixed ? .stays : locked ? .once : .follows
        exposure = hasServo ? .servo(holds: locked) : locked ? .once : .follows
    }
}
