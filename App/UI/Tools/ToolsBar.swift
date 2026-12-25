import CutmanCamera
import SwiftUI

/// LUT, PRO, Preset, Aiuti, Libero (Q1, Q5). Yellow: its panel is open, or it
/// changes what the phone would do and its drawing does not show it.
struct ToolsBar: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        HStack(spacing: 0) {
            tool(
                "LUT", .lut, value: host.lutInUse ?? String(localized: "Nessuno"), id: "camera.tool.lut", warning: host.lutWarning
            ) { LUTIcon(colors: .of(lutID: host.lutWarning == nil ? controller.book.current.lutID : nil)) }
            tool("PRO", .pro, isOn: host.isAnythingFixed, value: host.fixedText, id: "camera.tool.pro") {
                ProIcon(iso: host.position(.iso), shutter: host.position(.shutter), kelvin: host.position(.whiteBalance))
            }
            tool("Preset", .presets, value: host.presetSpoken, id: "camera.tool.preset") {
                PresetIcon(selection: controller.book.activeID)
            }
            tool(String(localized: "Aiuti"), .aids, isOn: hasAids, value: hasAids
                    ? String(localized: "Accesi") : String(localized: "Spenti"), id: "camera.tool.aids") {
                AidsIcon(isOn: hasAids)
            }
            clean
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.glass, in: RoundedRectangle(cornerRadius: 20))
        .disabled(controller.state == .off)
    }

    private var hasAids: Bool { controller.aids != CameraAids() }

    private var clean: some View {
        Button {
            host.hideControls()
        } label: {
            ToolLabel(title: String(localized: "Libero")) { ClearViewIcon(isClear: host.isClean) }.foregroundStyle(Palette.text)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Libero")
        .accessibilityHint("Nasconde tutti i comandi: resta solo l'immagine")
        .accessibilityIdentifier("camera.clean")
    }

    private func tool(
        _ title: String, _ panel: CameraHost.Panel, isOn: Bool = false, value: String, id: String,
        warning: String? = nil, @ViewBuilder icon: () -> some View
    ) -> some View {
        let isOpen = host.panel == panel
        return Button {
            host.panel = isOpen ? nil : panel
        } label: {
            ToolLabel(title: title, icon: icon)
                .overlay(alignment: .topTrailing) {
                    if warning != nil {
                        Image(systemName: "exclamationmark.triangle.fill").font(.caption2).offset(x: 6, y: -2)
                    }
                }
                .foregroundStyle(warning != nil ? Palette.orange : isOpen || isOn ? Palette.yellow : Palette.text)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(warning.map { "\(value), \($0)" } ?? value)
        .accessibilityHint(isOpen ? String(localized: "Chiude i comandi") : String(localized: "Apre i comandi"))
        .accessibilityIdentifier(id)
    }
}

/// A drawing over a small word.
private struct ToolLabel<Icon: View>: View {
    let title: String
    @ViewBuilder let icon: Icon

    var body: some View {
        VStack(spacing: 3) {
            icon.frame(width: 25, height: 25)
            Text(title).condensed(.caption).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .contentShape(Rectangle())
        // Said by the button: a word of its own would lie over it.
        .accessibilityHidden(true)
    }
}
