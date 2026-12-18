/// What a colour MEANS on the screens (approved with N4-N6, Artiom
/// 2026-12-18). The app maps each role to its colour; the view-models only
/// say the role, so the rule is tested here without SwiftUI.
public enum ColorRole: String, Sendable, Hashable, CaseIterable {
    /// Yellow: a video is being prepared or sent; arrivals.
    case sending
    /// Blue: all parts are on the regia, which is checking the whole file.
    case verifying
    /// Green: delivered (confirmed by the regia), or connected.
    case delivered
    /// Red: stopped, or the regia cannot be reached.
    case stopped
    /// Grey: waiting in the queue, nothing to say.
    case neutral
}
