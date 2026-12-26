import CutmanAppModel
import SwiftUI

/// The tiles, each with the value in use (Q10).
struct SettingsHome: View {
    let host: CameraHost
    let model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 1 : 2),
            spacing: 10
        ) {
            ForEach(SettingsPage.tiles) { tile($0) }
        }
        SwitchCard(title: String(localized: "Modalità serata"), detail: EveningSwitch.detail(model), isOn: EveningSwitch.isOn(model)) {
            PlainIcon(.moon)
        }
        .disabled(model.isCameraRecording)
        .accessibilityIdentifier("settings.evening")
        row(.buttons)
        row(.phone)
    }

    private func row(_ page: SettingsPage) -> some View {
        Button {
            host.settingsPage = page
        } label: {
            HStack(spacing: 12) {
                page.icon(host).frame(width: 24, height: 24)
                Text(page.title).font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                Text(page.value(host)).condensed(.callout).foregroundStyle(Palette.yellow).lineLimit(1).minimumScaleFactor(0.7)
                PlainIcon(.forward).frame(width: 18, height: 18)
            }
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(page.title)
        .accessibilityValue(page.value(host))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("settings.\(page.rawValue)")
    }

    private func tile(_ page: SettingsPage) -> some View {
        Button {
            host.settingsPage = page
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                page.icon(host).frame(width: 27, height: 27)
                Spacer(minLength: 8)
                VStack(alignment: .leading, spacing: 0) {
                    Text(page.title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text)
                    Text(page.value(host)).condensed(.callout).foregroundStyle(Palette.yellow)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            .foregroundStyle(Palette.text)
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(page.title)
        .accessibilityValue(page.value(host))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("settings.\(page.rawValue)")
    }
}

/// The same pages in the list of a phone lying down (Q18, Q19).
struct SettingsList: View {
    let host: CameraHost
    let model: AppModel

    var body: some View {
        ScrollView {
            // Nine rows in the height of an iPhone lying down (S14).
            VStack(spacing: 2) {
                ForEach(SettingsPage.list) { row($0) }
                Toggle(isOn: EveningSwitch.isOn(model)) {
                    HStack(spacing: 11) {
                        PlainIcon(.moon).frame(width: 23, height: 23)
                        Text("Serata").condensed(.body).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(Palette.text)
                }
                .tint(Palette.switchOn)
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .disabled(model.isCameraRecording)
                .opacity(model.isCameraRecording ? 0.45 : 1)
                .accessibilityLabel("Modalità serata")
                .accessibilityHint(EveningSwitch.detail(model))
                .accessibilityIdentifier("settings.evening")
            }
            .padding(.vertical, 10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(width: 196)
        .background(Palette.list)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func row(_ page: SettingsPage) -> some View {
        let open = host.settingsPage ?? .format
        let isOpen = page == (open.parent ?? open)
        return Button {
            host.settingsPage = page
        } label: {
            HStack(spacing: 11) {
                page.icon(host).frame(width: 23, height: 23)
                Text(page.shortTitle).condensed(.body).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isOpen ? Palette.yellow : Palette.text)
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(isOpen ? Palette.border : .clear, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(page.title)
        .accessibilityValue(page.value(host))
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("settings.\(page.rawValue)")
    }
}

/// «Modalità serata», the same in both. It closes the camera: not while it
/// records.
@MainActor
enum EveningSwitch {
    static func detail(_ model: AppModel) -> String {
        model.isCameraRecording
            ? String(localized: "Dopo la ripresa: chiude la camera")
            : String(localized: "Schermo scurito, app aperta. Tieni il telefono in carica")
    }

    static func isOn(_ model: AppModel) -> Binding<Bool> {
        Binding(get: { model.isEveningMode }, set: { model.setEveningMode($0) })
    }
}
