import CutmanCamera
import SwiftUI

/// The format of the operator's file, the drive and the minutes left (P3-P6), in the top bar or in a row
/// under it.
struct TakeSignsView: View {
    let signs: TakeSigns
    let space: SpaceBudget.Level

    var body: some View {
        HStack(spacing: 12) {
            if let badge = signs.badge {
                Text(Self.short(badge))
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Palette.background)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(signs.isBadgeOff ? Palette.muted : Palette.yellow, in: RoundedRectangle(cornerRadius: 5))
                    .fixedSize()
                    .accessibilityLabel(
                        signs.isBadgeOff
                            ? String(localized: "Salva \(badge.name), fermo")
                            : String(localized: "Salva \(badge.name)"))
                    .accessibilityIdentifier("camera.saveFormat")
            }
            if let drive = signs.drive {
                HStack(spacing: 4) {
                    PlainIcon(.usb).frame(width: 19, height: 19)
                    Text(drive.text).fontWeight(.medium).monospacedDigit()
                }
                .foregroundStyle(drive.isTrouble ? Palette.yellow : Palette.text)
                .accessibilityElement()
                .accessibilityLabel(drive.spoken)
                .accessibilityIdentifier("camera.drive")
            }
            if let left = signs.minutes {
                HStack(spacing: 3) {
                    // Next to the drive's: whose they are.
                    if signs.drive != nil { Image(systemName: "iphone").font(.footnote) }
                    Text(CameraWords.minutes(left)).fontWeight(.medium).monospacedDigit()
                }
                .foregroundStyle(spaceColor)
                .accessibilityElement()
                .accessibilityLabel((signs.drive == nil
                        ? "" : String(localized: "Telefono.") + " ") + CameraWords.minutesSpoken(left))
                .accessibilityIdentifier("camera.minutes")
            }
        }
        .minimumScaleFactor(0.7)
    }

    /// One word: the rest is in the settings.
    static func short(_ format: FileFormat) -> String {
        switch (format.codec, format.colour) {
        case (.proRes, _): "PRORES"
        case (_, .log): "LOG"
        case (_, .hdr): "HDR"
        default: format.codec.name
        }
    }

    private var spaceColor: Color {
        switch space {
        case .enough: signs.areMinutesShort ? Palette.yellow : Palette.text
        case .warning: Palette.yellow
        case .stop: Palette.red
        }
    }
}

/// The row under the top bar, where the bar has no room for them.
struct TakeSignsRow: View {
    static let height = 28.0

    let controller: CameraController
    let layout: CameraLayout

    static func isShown(_ controller: CameraController, _ layout: CameraLayout) -> Bool {
        !layout.hasSignsInBar && TakeSigns(controller, isRoomy: true).hasFiles
    }

    var body: some View {
        if Self.isShown(controller, layout) {
            TakeSignsView(signs: TakeSigns(controller, isRoomy: true), space: controller.space)
                .font(.subheadline.weight(.semibold))
                .fontWidth(.condensed)
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .frame(height: Self.height)
                .background(Palette.glass)
        }
    }
}
