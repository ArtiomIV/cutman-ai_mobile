import CutmanAppModel
import SwiftUI

/// The sheet that is open, over the camera.
struct SheetsOverCamera: View {
    let host: CameraHost
    @Bindable var model: AppModel
    let layout: CameraLayout

    var body: some View {
        ZStack {
            if let sheet = model.sheet {
                SheetPlace(layout: layout, wide: sheet == .settings, close: close) {
                    switch sheet {
                    case .connections:
                        SheetBody(
                            title: sheet.title, identifier: sheet.screenIdentifier, rows: ConnectionsSheet.rows(model),
                            layout: layout, host: host, close: close
                        ) { ConnectionsSheet(model: model, isLandscape: layout.isLandscape) }
                    case .transfers:
                        SheetBody(
                            title: sheet.title, identifier: sheet.screenIdentifier, rows: TransfersSheet.rows(model),
                            layout: layout, host: host, close: close
                        ) {
                            TransfersSheet(model: model)
                        } footer: {
                            PickFromGallery(model: model)
                        }
                    case .settings:
                        SettingsSheet(host: host, model: model, layout: layout, close: close)
                    }
                }
                .id(sheet)
            }
        }
        .animation(.easeOut(duration: 0.22), value: model.sheet)
    }

    private func close() { model.sheet = nil }
}
