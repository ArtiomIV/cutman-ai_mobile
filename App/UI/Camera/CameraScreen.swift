import CutmanAppModel
import SwiftUI

/// «Camera», the first tab (T16.18, sketches O1-O22).
struct CameraScreen: View {
    var body: some View {
        Color.black
            .ignoresSafeArea()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AppTab.camera.screenIdentifier)
    }
}
