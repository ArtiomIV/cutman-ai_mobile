import CutmanTransfer
import Foundation

/// The video on its way to the regia, among those sent with it: «Video 2 di 3 ·
/// 64 %». Only from what the queue knows.
public struct RegiaSending: Sendable, Hashable {
    public let number: Int
    public let total: Int
    /// 0...1: the bytes of the video the regia confirmed.
    public let progress: Double

    /// `nil` when no part travels: still being prepared, or being checked.
    ///
    /// The videos sent together are those that go on by themselves in this
    /// evening and, going back, those delivered after the oldest one counted was
    /// made: one sent again after an hour counts what went meanwhile.
    public init?(_ items: [TransferItem]) {
        let waiting = items.filter { AppModel.goesOnByItself($0) && $0.stopReason != .eventChanged }
        var travelling: [(TransferItem, Double)] = []
        var arrived = 0
        for item in waiting {
            switch TransferPhase(item) {
            case .sending(let progress): travelling.append((item, progress))
            case .verifying: arrived += 1
            default: break
            }
        }
        guard let current = travelling.min(by: { $0.0.createdAt < $1.0.createdAt }) else { return nil }
        var since = waiting.map(\.createdAt).min() ?? current.0.createdAt
        var delivered = 0
        let over = items.compactMap { item in item.deliveredAt.map { (item.createdAt, $0) } }.sorted { $0.1 > $1.1 }
        for (created, at) in over {
            guard at >= since else { break }
            delivered += 1
            since = min(since, created)
        }
        number = delivered + arrived + 1
        total = delivered + waiting.count
        progress = current.1
    }

    public var headline: String { String(localized: "Invio alla regia") }

    public var detail: String {
        let percent = ScreenFormat.percent(progress)
        return total == 1
            ? String(localized: "1 video in invio · \(percent)")
            : String(localized: "Video \(String(number)) di \(String(total)) · \(percent)")
    }
}

extension AppModel {
    /// `nil` also when the queue waits: regia away or not in use, phone hot.
    public var regiaSending: RegiaSending? { isSending ? RegiaSending(items) : nil }
}
