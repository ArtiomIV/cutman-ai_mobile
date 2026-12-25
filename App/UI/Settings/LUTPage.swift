import CutmanCamera
import SwiftUI
import UniformTypeIdentifiers

/// Q14: the LUTs by their thumbnails; made and brought in from here.
struct LUTPage: View {
    let host: CameraHost
    let controller: CameraController
    @State private var card: PageCard?
    @State private var isPicking = false
    @State private var shared: SharedFile?

    private struct SharedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        Group {
            SwitchCard(
                title: String(localized: "LUT nel video"), detail: String(localized: "Spento: lo vedi solo sullo schermo"),
                isOn: Binding(
                    get: { controller.book.current.lutInVideo },
                    set: { on in Task { await host.change { $0.lutInVideo = on } } })
            ) { PlainIcon(.film) }
            .accessibilityIdentifier("lut.inVideo")
            if let warning = host.lutWarning { SettingsNote(text: String(localized: "Il LUT \(warning).")) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                tile(nil)
                ForEach(controller.luts) { tile($0) }
            }
            if let block = host.newLUTBlock { SettingsNote(text: block) }
            ButtonPair {
                IconButton(String(localized: "Crea"), .edit) { host.createLUT() }
                    .accessibilityIdentifier("lut.create")
                IconButton(String(localized: "Importa .cube"), .file) { isPicking = true }
                    .accessibilityIdentifier("lut.import")
            }
            .disabled(host.newLUTBlock != nil)
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: UTType.cubeFiles) { host.picked($0) }
        .sheet(item: $shared) { ShareSheet(file: $0.url) }
        .pageCard($card, host: host)
        .onAppear {
            host.showThumbnails(true, for: "page")
            if let name = host.firstDelete, let item = controller.luts.first(where: { $0.name == name }) {
                host.firstDelete = nil
                ask(toDelete: item)
            }
        }
        .onDisappear { host.showThumbnails(false, for: "page") }
    }

    /// `nil` = «Nessuno».
    private func tile(_ item: LUTItem?) -> some View {
        let isOn = controller.book.current.lutID == item?.id
        let isDamaged = item?.isDamaged ?? false
        let name = item?.name ?? LUTLibrary.noneName
        return Button {
            Task { await host.choose(lut: item?.id) }
        } label: {
            VStack(spacing: 0) {
                LUTPicture(host: host, controller: controller, id: item?.id, isDamaged: isDamaged)
                    .frame(maxWidth: .infinity, minHeight: 62, maxHeight: 62)
                    .clipped()
                Text(name)
                    .condensed(.subheadline)
                    .foregroundStyle(isDamaged ? Palette.red : isOn ? Palette.yellow : Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 7)
            }
            .background(Palette.card)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isOn ? Palette.yellow : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name). \(item?.originText ?? String(localized: "Colori del telefono"))")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("lut.\(name)")
        .overlay(alignment: .topTrailing) {
            if let item, item.isEditable { menu(item) }
        }
    }

    private func menu(_ item: LUTItem) -> some View {
        MoreMenu(name: item.name, isOverPicture: true) {
            Button("Rinomina", systemImage: "pencil") {
                card = .name(title: String(localized: "Rinomina il LUT"), start: item.name, detail: nil, action: String(localized: "Salva")) {
                    await host.rename(lut: item, to: $0)
                }
            }
            if !item.isDamaged {
                Button("Duplica", systemImage: "plus.square.on.square") { Task { await host.duplicate(lut: item) } }
            }
            if item.canExport {
                Button("Esporta come .cube", systemImage: "square.and.arrow.up") {
                    Task { shared = await host.export(lut: item).map(SharedFile.init) }
                }
            }
            Button("Elimina", systemImage: "trash", role: .destructive) { ask(toDelete: item) }
        }
    }

    private func ask(toDelete item: LUTItem) {
        card = .delete(title: String(localized: "Eliminare il LUT «\(item.name)»?"), text: host.deleteText(lut: item)) {
            await host.delete(lut: item)
        }
    }
}
