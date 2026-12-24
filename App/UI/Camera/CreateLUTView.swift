import CutmanCamera
import SwiftUI

/// «Crea il tuo LUT» over the whole screen (O5, O13): the live picture, six
/// sliders, a name.
struct CreateLUTView: View {
    let host: CameraHost
    let controller: CameraController
    @Bindable var draft: LUTDraft
    let layout: CameraLayout
    @Binding var slot: PicturePlace
    @State private var field: CGRect?
    /// Of the sliders, with nothing cut.
    @State private var slidersHeight = 0.0
    @State private var footHeight = 0.0

    var body: some View {
        GeometryReader { proxy in
            KeyboardReader { keyboard in
                content(proxy.size)
                    .environment(\.cardField, $field)
                    .coordinateSpace(name: "card")
                    .offset(
                        y: -KeyboardDodge.offset(
                            top: 0, height: proxy.size.height, field: field.map { $0.maxY }, keyboard: keyboard, screen: proxy.size.height)
                    )
            }
        }
        .background(Palette.background)
        .ignoresSafeArea()
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera.create")
        .accessibilityAddTraits(.isModal)
    }

    @ViewBuilder
    private func content(_ size: CGSize) -> some View {
        let insets = host.place.insets
        if layout.isLandscape {
            HStack(spacing: 18) {
                VStack(spacing: 8) {
                    PictureSlot(place: $slot, state: controller.state)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    foot
                }
                .frame(width: (size.width - insets.leading - insets.trailing) * 0.52)
                sliders(columns: 1)
            }
            .padding(.leading, max(insets.leading, 18))
            .padding(.trailing, max(insets.trailing, 18))
            .padding(.top, 12)
            .padding(.bottom, max(insets.bottom, 10))
        } else {
            let free = size.height - insets.top - insets.bottom - footHeight - slidersHeight - 44
            VStack(spacing: 12) {
                PictureSlot(place: $slot, state: controller.state)
                    .aspectRatio(9 / 16, contentMode: .fit)
                    .frame(height: min(max(free, 170), 440))
                sliders(columns: 2)
                foot.onGeometryChange(for: Double.self) { $0.size.height } action: { footHeight = $0 }
            }
            .padding(.horizontal, 18)
            .padding(.top, insets.top + 8)
            .padding(.bottom, max(insets.bottom, 12))
        }
    }

    private func sliders(columns: Int) -> some View {
        ScrollView {
            VStack(spacing: columns == 1 ? 0 : 8) {
                start
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: columns), spacing: columns == 1 ? 0 : 8
                ) {
                    ForEach(LUTRecipe.Slider.allCases) { slider($0) }
                }
            }
            .onGeometryChange(for: Double.self) { $0.size.height } action: { slidersHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var start: some View {
        HStack {
            Text("Parti da").font(.subheadline).foregroundStyle(Palette.text).accessibilityHidden(true)
            Spacer(minLength: 8)
            Menu {
                Picker("Parti da", selection: Binding(get: { draft.baseID }, set: { host.start(draft, from: $0) })) {
                    Text("Zero").tag(String?.none)
                    ForEach(controller.luts.filter { !$0.isDamaged }) { Text($0.name).tag(Optional($0.id)) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(draft.baseID.map(controller.lutName) ?? "Zero").lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.yellow)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Parti da")
            .accessibilityValue(draft.baseID.map(controller.lutName) ?? "Zero")
            .accessibilityIdentifier("create.start")
        }
    }

    private func slider(_ slider: LUTRecipe.Slider) -> some View {
        let value = draft.recipe[slider]
        let text = CameraSettings.signed(value)
        return VStack(spacing: -8) {
            HStack {
                Text(slider.name).font(.subheadline)
                Spacer(minLength: 4)
                Text(text).font(.subheadline.monospaced())
            }
            .lineLimit(1)
            .foregroundStyle(Palette.text)
            .accessibilityHidden(true)
            ValueSlider(name: slider.name, value: Double(value), range: -100...100, step: 5, text: text) { new in
                host.adjust(draft, slider, to: Int(new.rounded()))
            }
            .accessibilityIdentifier("create.\(slider.rawValue)")
        }
    }

    private var foot: some View {
        VStack(spacing: 4) {
            NameField(name: $draft.name, problem: draft.problem)
            HStack(spacing: 10) {
                Button("Annulla") { host.dismissCard() }
                    .buttonStyle(.ghost)
                    .accessibilityIdentifier("card.cancel")
                Button("Azzera") { host.reset(draft) }
                    .buttonStyle(.ghost)
                    .disabled(draft.recipe.isZero)
                    .accessibilityIdentifier("create.reset")
                Button {
                    Task { await host.saveCreated() }
                } label: {
                    if draft.isSaving { ProgressView().tint(Palette.background) } else { Text("Salva e usa") }
                }
                .buttonStyle(.primary)
                .accessibilityLabel(draft.isSaving ? "Salvo" : "Salva e usa")
                .accessibilityIdentifier("card.done")
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .disabled(draft.isSaving)
        }
    }
}
