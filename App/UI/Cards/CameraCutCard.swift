import CutmanAppModel
import CutmanCamera
import SwiftUI

/// O15d: what stopped the recording, what became of the video.
struct CameraCutCard: View {
    let host: CameraHost
    let cut: ClosedRecording
    let layout: CameraLayout

    var body: some View {
        ZStack(alignment: layout.isLandscape ? .center : .bottom) {
            Color.black.opacity(0.65)
                .accessibilityHidden(true)
            ScrollView {
                content
            }
            .scrollBounceBehavior(.basedOnSize)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: layout.isLandscape ? 480 : .infinity)
            .background(Palette.sheet, in: RoundedRectangle(cornerRadius: layout.isLandscape ? 16 : 28))
            .overlay(
                RoundedRectangle(cornerRadius: layout.isLandscape ? 16 : 28).strokeBorder(Palette.border))
            .padding(.vertical, 16)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("camera.cut")
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(CameraWords.cutTitle(cut.cause))
                .font(.title3.weight(.semibold))
                .foregroundStyle(Palette.text)
                .accessibilityAddTraits(.isHeader)
            Text(CameraWords.cutText(cut, connection: host.connectionForLastTake, isHot: host.isTooHotToSend, copy: host.hasPhotos))
                .font(.subheadline)
                .foregroundStyle(Palette.muted)
            // Its line is always there: the buttons do not move when it goes.
            Text(host.resumeBlock ?? " ")
                .font(.footnote)
                .foregroundStyle(Palette.yellow)
                .accessibilityHidden(host.resumeBlock == nil)
            HStack(spacing: 10) {
                Button("Chiudi") { host.dismissCut() }
                    .buttonStyle(.ghost)
                Button("Riprendi") { Task { await host.record() } }
                    .buttonStyle(.primary)
                    .disabled(host.resumeBlock != nil)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
