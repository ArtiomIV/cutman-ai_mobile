import SwiftUI

/// «Do not unplug», at the top of what covers the notices of the camera.
extension View {
    func warnsOfDrive(_ host: CameraHost) -> some View { warning(host, width: 520, alignment: .top) }

    /// Over a card, which has the whole screen: lying down only on its left,
    /// where the picture is.
    func warnsOfDrive(_ host: CameraHost, over layout: CameraLayout) -> some View {
        warning(
            host, isShown: host.card?.hasNotices(isLandscape: layout.isLandscape) != true,
            width: layout.isLandscape ? 320 : 520, alignment: layout.isLandscape ? .topLeading : .top,
            insets: host.place.insets)
    }

    private func warning(
        _ host: CameraHost, isShown: Bool = true, width: CGFloat, alignment: Alignment, insets: EdgeInsets = .init()
    ) -> some View {
        overlay(alignment: alignment) {
            if isShown, let notice = host.closingNotice {
                CameraNoticeView(notice: notice) {}
                    .frame(maxWidth: width)
                    .padding(12)
                    .padding(insets)
                    // Every tap goes through it.
                    .allowsHitTesting(false)
            }
        }
    }
}
