import CutmanCamera
import SwiftUI

/// Everything over the picture, under the top bar: what the camera has to say
/// at the top; the tools with their panel, or the lenses, at the bottom.
struct CameraOverlay: View {
    let host: CameraHost
    let controller: CameraController
    let layout: CameraLayout

    private var hasBars: Bool { controller.aids.audio && host.card == nil }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if hasBars, layout.isLandscape {
                AudioBars(host: host, controller: controller, isVertical: true)
                    .padding(8)
                    .padding(.top, TakeSignsRow.isShown(controller, layout) ? TakeSignsRow.height : 0)
            }
            VStack(spacing: 0) {
                TakeSignsRow(controller: controller, layout: layout)
                if hasBars, !layout.isLandscape {
                    AudioBars(host: host, controller: controller, isVertical: false)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                }
                if let comparison = controller.comparison, host.card == nil { ComparisonLabels(comparison: comparison) }
                if let notice = host.notice, host.cut == nil, host.card?.hasNotices(isLandscape: layout.isLandscape) != true {
                    CameraNoticeView(notice: notice) { Task { await host.undoPreset() } }
                        .frame(maxWidth: 520)
                        // Not over the bars.
                        .padding(.horizontal, hasBars && layout.isLandscape ? 68 : 12)
                        .padding(.top, 8)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            Group {
                if layout.isLandscape { landscape } else { portrait }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .animation(.easeOut(duration: 0.15), value: host.notice)
        .animation(.easeOut(duration: 0.15), value: host.panel)
    }

    /// The tools at the bottom, what they open over them (Q1, Q2).
    private var portrait: some View {
        VStack(spacing: 8) {
            if hasPanel {
                panel
            } else {
                TurnHint(host: host)
                ZStack {
                    LensRow(host: host, controller: controller)
                    FocusLock(host: host, controller: controller).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            tools
        }
    }

    /// The tools on the side away from «Registra», what they open next to them
    /// (Q5-Q7).
    private var landscape: some View {
        VStack(spacing: 14) {
            if !hasPanel { TurnHint(host: host) }
            lyingBar
        }
    }

    private var lyingBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if !layout.isMirrored { tools.frame(width: layout.toolsWidth) }
            if hasPanel {
                panel
            } else {
                ZStack {
                    LensRow(host: host, controller: controller)
                        .frame(maxWidth: .infinity, alignment: layout.isMirrored ? .trailing : .leading)
                    FocusLock(host: host, controller: controller)
                        .frame(maxWidth: .infinity, alignment: layout.isMirrored ? .leading : .trailing)
                }
                .frame(height: CameraLayout.toolsHeight)
            }
            if layout.isMirrored { tools.frame(width: layout.toolsWidth) }
        }
    }

    private var tools: some View {
        ToolsBar(host: host, controller: controller).frame(height: CameraLayout.toolsHeight)
    }

    private var hasPanel: Bool { host.panel != nil && !(host.panel == .format && host.isRecording) }

    @ViewBuilder
    private var panel: some View {
        switch host.panel {
        case .format: FormatPanel(host: host, controller: controller, isLandscape: layout.isLandscape)
        case .lut: LUTPanel(host: host, controller: controller)
        case .pro: ProPanel(host: host, controller: controller)
        case .presets: PresetPanel(host: host, controller: controller)
        case .aids: AidsPanel(host: host, controller: controller)
        case nil: EmptyView()
        }
    }
}
