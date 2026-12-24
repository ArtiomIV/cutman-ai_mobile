import CutmanCamera
import SwiftUI

/// The notice at the top, the lenses and the padlock (or the format panel)
/// at the bottom.
struct CameraOverlay: View {
    let host: CameraHost
    let controller: CameraController
    let layout: CameraLayout

    private var hasBars: Bool { controller.aids.audio && host.card == nil }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if hasBars, layout.isLandscape {
                AudioBars(host: host, controller: controller, isVertical: true).padding(8)
            }
            VStack(spacing: 0) {
                if hasBars, !layout.isLandscape {
                    AudioBars(host: host, controller: controller, isVertical: false)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                }
                if let notice = host.notice, host.cut == nil {
                    CameraNoticeView(notice: notice) {
                        Task { await host.undoPreset() }
                    }
                        .frame(maxWidth: 520)
                        // Not over the bars.
                        .padding(.horizontal, hasBars && layout.isLandscape ? 68 : 12)
                        .padding(.top, 8)
                }
                if let comparison = controller.comparison, host.card == nil { labels(comparison) }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 10) {
                Spacer(minLength: 0)
                switch host.panel {
                case .format where !host.isRecording:
                    CameraFormatPanel(host: host, controller: controller, isLandscape: layout.isLandscape)
                case .lut:
                    LUTPanel(host: host, controller: controller, isLandscape: layout.isLandscape)
                case .pro:
                    ProPanel(
                        host: host, controller: controller, isLandscape: layout.isLandscape,
                        isNarrow: layout.overlay.width < 600)
                case .presets:
                    PresetPanel(host: host, controller: controller, isLandscape: layout.isLandscape)
                case .aids:
                    AidsPanel(host: host, controller: controller, isLandscape: layout.isLandscape)
                default:
                    if !layout.isLandscape { HStack { lenses; Spacer(minLength: 8); padlock }.padding(.horizontal, 12) }
                }
                // Upright there is room for both: the panel opens over the
                // pills, and a second tap closes it.
                if !layout.isLandscape {
                    CameraPills(host: host, controller: controller)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                } else if host.panel == nil || (host.panel == .format && host.isRecording) {
                    HStack(spacing: 8) {
                        CameraPills(host: host, controller: controller)
                        Spacer(minLength: 0)
                        lenses
                        Spacer(minLength: 0)
                        padlock
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: host.notice)
    }

    /// On the two sides of the line, in the middle of the video.
    private func labels(_ comparison: Comparison) -> some View {
        HStack(spacing: 24) {
            Text(comparison.left).frame(maxWidth: .infinity, alignment: .trailing)
            Text(comparison.right).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(Palette.text)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .shadow(color: .black, radius: 2)
        .padding(.top, 10)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("camera.comparison")
    }

    private var lenses: some View { LensRow(host: host, controller: controller) }

    private var padlock: some View {
        Button {
            Task { await host.toggleFocusLock() }
        } label: {
            Image(systemName: controller.isFocusLocked ? "lock.fill" : "lock.open")
                .font(.body)
                .foregroundStyle(controller.isFocusLocked ? Palette.yellow : Palette.text)
                .frame(width: 44, height: 44)
                .background(Color.black.opacity(0.7), in: Circle())
        }
        .disabled(controller.state == .off)
        .accessibilityLabel(controller.isFixed(.focus) ? "Blocca l'esposizione" : "Blocca fuoco ed esposizione")
        .accessibilityValue(controller.isFocusLocked ? "Bloccati" : "Automatici")
        .accessibilityIdentifier("camera.lock")
    }
}

/// The ways to the panels (O1, O6): yellow when it is not how the phone would
/// do. Which one is in use is in the panel, never here: it took the room of
/// the lenses. VoiceOver hears it.
struct CameraPills: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        HStack(spacing: 8) {
            pill(
                "LUT", .lut, isOn: controller.book.current.lutID != nil, value: host.lutInUse ?? "Nessuno",
                id: "camera.pill.lut", warning: host.lutWarning)
            pill("PRO", .pro, isOn: host.isAnythingFixed, value: host.fixedText, id: "camera.pill.pro")
            pill(
                "Preset", .presets, isOn: controller.book.active != nil, value: host.presetSpoken,
                id: "camera.pill.preset")
            pill("Aiuti", .aids, isOn: controller.aids != CameraAids(), id: "camera.pill.aids", icon: "eye")
            clean
        }
        .fixedSize()
    }

    private var clean: some View {
        Button {
            host.hideControls()
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.text)
                .frame(width: 44, height: 44)
                .background(Color.black.opacity(0.7), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(controller.state == .off)
        .accessibilityLabel("Solo l'immagine")
        .accessibilityHint("Nasconde tutti i comandi")
        .accessibilityIdentifier("camera.clean")
    }

    private func pill(
        _ title: String, _ panel: CameraHost.Panel, isOn: Bool, value: String = "", id: String,
        icon: String? = nil, warning: String? = nil
    ) -> some View {
        let isOpen = host.panel == panel
        return Button {
            host.panel = isOpen ? nil : panel
        } label: {
            HStack(spacing: 5) {
                if warning != nil { Image(systemName: "exclamationmark.triangle.fill") }
                if let icon { Image(systemName: icon) } else { Text(title) }
            }
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(warning != nil ? Palette.orange : isOn ? Palette.yellow : Palette.text)
                .padding(.horizontal, icon == nil ? 14 : 0)
                .frame(minWidth: 44, minHeight: 44)
                .background(Color.black.opacity(0.7), in: Capsule())
                .overlay(Capsule().strokeBorder(isOpen ? Palette.yellow : .clear))
                .contentShape(Capsule())
                // Said by the button: a word of its own would lie over it.
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .disabled(controller.state == .off)
        .accessibilityLabel(title)
        .accessibilityValue(warning.map { "\(value), \($0)" } ?? value)
        .accessibilityHint(isOpen ? "Chiude i comandi" : "Apre i comandi")
        .accessibilityIdentifier(id)
    }
}

/// The lenses of this phone. While recording, those without the rate in use
/// are dimmed, and say why when touched.
private struct LensRow: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        HStack(spacing: 0) {
            ForEach(controller.capabilities.lenses) { lens in
                let isOn = lens.id == controller.lensID
                let isAllowed = controller.canSelect(lens: lens.id)
                Button {
                    Task { await host.select(lens: lens.id) }
                } label: {
                    Text(CameraWords.lens(isOn ? lens.zoom * controller.zoom : lens.zoom))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(isOn ? Palette.yellow : Palette.text)
                        .frame(width: 48, height: 44)
                        .contentShape(Rectangle())
                }
                .opacity(isAllowed ? 1 : 0.35)
                .accessibilityLabel("Obiettivo \(CameraWords.lens(lens.zoom))")
                .accessibilityHint(isAllowed ? "" : "Non arriva ai fotogrammi al secondo di questa registrazione")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
        .background(Color.black.opacity(0.7), in: Capsule())
    }
}
