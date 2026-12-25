import CutmanAppModel
import SwiftUI
import UIKit

/// «Apri Impostazioni» of iOS. It leaves the app, and that would end a
/// recording: off meanwhile.
struct IOSSettingsButton: View {
    var kind = CutmanButtonStyle.Kind.small
    var isRecording = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button(isRecording
                ? String(localized: "Impostazioni: dopo la ripresa") : String(localized: "Apri Impostazioni")) {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
        .buttonStyle(CutmanButtonStyle(kind: kind))
        .disabled(isRecording)
    }
}

/// What the library does not allow, and where to change it.
struct LibraryNoticeCard: View {
    let notice: LibraryNotice
    let isRecording: Bool

    var body: some View {
        Card(border: Palette.red) {
            Text(notice.message)
                .font(.subheadline)
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
            IOSSettingsButton(isRecording: isRecording)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.notice")
    }
}
