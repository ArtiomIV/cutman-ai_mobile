import CutmanCamera
import SwiftUI

/// «Crea LUT» (Q22, Q23): six sliders and a name. Upright, over the bottom of
/// the camera, that stays where it is; lying down, beside the whole picture.
/// Before and after are always there.
struct CreateLUTView: View {
    let host: CameraHost
    let controller: CameraController
    @Bindable var draft: LUTDraft
    let layout: CameraLayout
    @Binding var slot: PicturePlace
    @State private var field: CGRect?
    /// Of the rows, with nothing cut.
    @State private var rowsHeight = 0.0

    private static let sheetWidth = 312.0

    var body: some View {
        GeometryReader { proxy in
            KeyboardReader { keyboard in
                content(proxy.size, lifted: lift(keyboard, in: proxy.size.height))
                    .environment(\.cardField, $field)
                    .coordinateSpace(name: "card")
            }
        }
        .ignoresSafeArea()
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera.create")
        .accessibilityAddTraits(.isModal)
    }

    private func lift(_ keyboard: Double, in height: Double) -> Double {
        KeyboardDodge.offset(top: 0, height: height, field: field.map { $0.maxY }, keyboard: keyboard, screen: height)
    }

    @ViewBuilder
    private func content(_ size: CGSize, lifted: Double) -> some View {
        let insets = host.place.insets
        if layout.isLandscape {
            HStack(spacing: 12) {
                PictureSlot(place: $slot, state: controller.state)
                    .aspectRatio(16 / 9 * host.seenPart.width / host.seenPart.height, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.leading, max(insets.leading, 12))
                sheet(rowHeight: 40)
                    .padding(.top, 10)
                    .padding(.leading, 14)
                    .padding(.trailing, max(insets.trailing, 20))
                    .padding(.bottom, max(insets.bottom - 6, 12))
                    .frame(width: Self.sheetWidth + max(0, insets.trailing - 24))
                    .background(Palette.sheet)
                    .offset(y: -lifted)
            }
            .background(Color.black)
        } else {
            VStack(spacing: 0) {
                // What is left of the camera; nothing of it answers meanwhile.
                PictureSlot(place: $slot, state: controller.state, isWindow: true)
                    .overlay(alignment: .top) {
                        VStack(spacing: 8) {
                            if let comparison = controller.comparison { ComparisonLabels(comparison: comparison) }
                            if let notice = host.notice {
                                CameraNoticeView(notice: notice) {}.frame(maxWidth: 520).padding(.horizontal, 12)
                            }
                        }
                        .padding(.top, layout.topBar.maxY + (TakeSignsRow.isShown(controller, layout) ? TakeSignsRow.height : 0))
                        .allowsHitTesting(false)
                    }
                    .frame(minHeight: size.height * 0.42)
                sheet(rowHeight: 44)
                    .padding(.top, 12)
                    .padding(.horizontal, 18)
                    .padding(.bottom, max(insets.bottom - 8, 18))
                    .background(Palette.sheet, in: UnevenRoundedRectangle(cornerRadii: .init(topLeading: 28, topTrailing: 28)))
                    .offset(y: -lifted)
                    .layoutPriority(1)
            }
        }
    }

    private func sheet(rowHeight: Double) -> some View {
        VStack(spacing: 8) {
            header
            FadingScroll(height: $rowsHeight) {
                VStack(spacing: 0) {
                    ForEach(LUTRecipe.Slider.allCases) { slider($0).frame(minHeight: rowHeight) }
                    start.frame(minHeight: rowHeight)
                }
            }
            // The last row may be under the edge.
            .scrollIndicatorsFlash(onAppear: true)
            .frame(maxHeight: rowsHeight == 0 ? nil : rowsHeight)
            foot
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text("Crea LUT").condensed(.title2).foregroundStyle(Palette.text).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button("Azzera") { host.reset(draft) }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.yellow)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .opacity(draft.recipe.isZero ? 0.45 : 1)
                .disabled(draft.recipe.isZero)
                .accessibilityHint("Tutti i cursori a zero")
                .accessibilityIdentifier("create.reset")
            RoundButton(name: String(localized: "Annulla"), side: 44) {
                host.dismissCard()
            } icon: {
                PlainIcon(.close).frame(width: 20, height: 20)
            }
            .accessibilityIdentifier("card.cancel")
        }
        .lineLimit(1)
        .disabled(draft.isSaving)
    }

    private func slider(_ slider: LUTRecipe.Slider) -> some View {
        let value = draft.recipe[slider]
        let text = CameraSettings.signed(value)
        return HStack(spacing: 10) {
            Text(slider.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 92, alignment: .leading)
                .accessibilityHidden(true)
            ValueSlider(name: slider.name, value: Double(value), range: -100...100, step: 5, text: text) { new in
                host.adjust(draft, slider, to: Int(new.rounded()))
            }
            .accessibilityIdentifier("create.\(slider.rawValue)")
            Text(text)
                .condensed(.body)
                .monospacedDigit()
                .foregroundStyle(value == 0 ? Palette.text : Palette.yellow)
                .frame(width: 40, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private var start: some View {
        HStack {
            Text("Parti da").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text).accessibilityHidden(true)
            Spacer(minLength: 8)
            Menu {
                Picker("Parti da", selection: Binding(get: { draft.baseID }, set: { host.start(draft, from: $0) })) {
                    Text("Zero").tag(String?.none)
                    ForEach(controller.luts.filter { !$0.isDamaged }) { Text($0.name).tag(Optional($0.id)) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(draft.baseID.map(controller.lutName) ?? String(localized: "Zero")).condensed(.body).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
                .foregroundStyle(Palette.yellow)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Parti da")
            .accessibilityValue(draft.baseID.map(controller.lutName) ?? String(localized: "Zero"))
            .accessibilityIdentifier("create.start")
        }
    }

    private var foot: some View {
        VStack(alignment: .leading, spacing: 6) {
            NameProblem(text: draft.problem)
            HStack(spacing: 10) {
                NameTextField(name: $draft.name, isRefused: draft.problem != nil)
                Button {
                    Task { await host.saveCreated() }
                } label: {
                    if draft.isSaving { ProgressView().tint(Palette.background) } else { Text("Salva e usa") }
                }
                .buttonStyle(.primary)
                .frame(width: 124)
                .disabled(draft.isSaving)
                .accessibilityLabel(draft.isSaving ? String(localized: "Salvo") : String(localized: "Salva e usa"))
                .accessibilityIdentifier("card.done")
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("card")) } action: { field = $0 }
    }
}
