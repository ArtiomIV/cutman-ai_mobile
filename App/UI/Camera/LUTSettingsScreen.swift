import CutmanCamera
import SwiftUI
import UniformTypeIdentifiers

/// «Impostazioni › Camera › LUT» (O6, O19).
struct LUTSettingsScreen: View {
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
        SettingsColumns {
            Card {
                row(nil)
                ForEach(controller.luts) { item in
                    Divider().overlay(Palette.border)
                    row(item)
                }
            }
        } right: {
            Card {
                SwitchRow(
                    title: "LUT nel video",
                    detail: "Acceso: il video arriva in regia già con questi colori. Spento: il LUT si vede solo sullo schermo.",
                    isOn: Binding(
                        get: { controller.book.current.lutInVideo },
                        set: { on in Task { await host.change { $0.lutInVideo = on } } }))
            }
            if let block = host.newLUTBlock { SettingsNote(text: block) }
            Button("Importa un file .cube") { isPicking = true }
                .buttonStyle(.ghost)
                .disabled(host.newLUTBlock != nil)
                .accessibilityIdentifier("lut.import")
            Button("Crea il tuo LUT") { host.createLUT() }
                .buttonStyle(.primary)
                .disabled(host.newLUTBlock != nil)
                .accessibilityIdentifier("lut.create")
        }
        .navigationTitle("LUT")
        .accessibilityIdentifier("screen.lut")
        .fileImporter(isPresented: $isPicking, allowedContentTypes: UTType.cubeFiles) { host.picked($0) }
        .sheet(item: $shared) { file in
            ShareSheet(file: file.url).onDisappear { host.dropExport(file.url) }
        }
        .pageCard($card, host: host)
        .onAppear {
            host.showThumbnails(true, for: "page")
            if let id = host.firstDelete, let item = controller.luts.first(where: { $0.name == id }) {
                host.firstDelete = nil
                ask(toDelete: item)
            }
        }
        .onDisappear { host.showThumbnails(false, for: "page") }
    }

    /// `nil` = «Nessuno».
    private func row(_ item: LUTItem?) -> some View {
        let isOn = controller.book.current.lutID == item?.id
        let isDamaged = item?.isDamaged ?? false
        let name = item?.name ?? LUTLibrary.noneName
        let origin = item?.originText ?? "Colori del telefono"
        return HStack(spacing: 4) {
            Button {
                Task { await host.choose(lut: item?.id) }
            } label: {
                HStack(spacing: 10) {
                    LUTPicture(host: host, controller: controller, id: item?.id, isDamaged: isDamaged)
                        .frame(width: 74, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).foregroundStyle(isDamaged ? Palette.muted : Palette.text).lineLimit(2)
                        Text(origin).font(.footnote).foregroundStyle(isDamaged ? Palette.red : Palette.muted)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    if !isDamaged { ChoiceMark(isOn: isOn) }
                }
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name). \(origin)")
            .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("lut.\(name)")
            if let item, item.isEditable {
                MoreMenu(name: name) {
                    Button("Rinomina", systemImage: "pencil") {
                        card = .name(title: "Rinomina il LUT", start: name, detail: nil, action: "Salva") {
                            await host.rename(lut: item, to: $0)
                        }
                    }
                    if !isDamaged {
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
        }
    }

    private func ask(toDelete item: LUTItem) {
        card = .delete(title: "Eliminare il LUT «\(item.name)»?", text: host.deleteText(lut: item)) {
            await host.delete(lut: item)
        }
    }
}
