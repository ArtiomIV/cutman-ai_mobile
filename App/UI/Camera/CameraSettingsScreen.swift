import CutmanCamera
import SwiftUI
import UIKit

/// «Impostazioni › Camera» (O6): pushed from the settings, or a sheet over
/// the camera (`CameraSettingsSheet`). Every choice is kept at once.
struct CameraSettingsScreen: View {
    let host: CameraHost
    @Environment(\.openURL) private var openURL
    /// The movies the open question is about.
    @State private var toFree: [UUID] = []
    @State private var isAskingToFree = false
    @State private var page: CameraHost.CameraPage?
    @State private var card: PageCard?

    var body: some View {
        SettingsColumns {
            if let controller = host.controller {
                if controller.capabilities.lenses.isEmpty {
                    note("La fotocamera non è disponibile su questo dispositivo.")
                } else {
                    preset(controller)
                    format(controller)
                    light(controller)
                }
            } else if host.failure != nil {
                note("La fotocamera non si è accesa: apri la scheda Camera per riprovare.")
            } else {
                ProgressView().tint(Palette.yellow).frame(maxWidth: .infinity).padding(40)
            }
        } right: {
            if let controller = host.controller {
                if !controller.capabilities.lenses.isEmpty { stabilization(controller) }
                lut(controller)
                gallery(controller)
            }
        }
        .navigationTitle("Camera")
        .accessibilityIdentifier("screen.cameraSettings")
        .undoBar(host, isShown: page == nil)
        .pageCard($card, host: host)
        .navigationDestination(item: $page) { page in
            if let controller = host.controller {
                switch page {
                case .lut: LUTSettingsScreen(host: host, controller: controller)
                case .presets: PresetSettingsScreen(host: host, controller: controller)
                }
            }
        }
        .onAppear { host.watchValues(true, for: "settings") }
        .onDisappear { host.watchValues(false, for: "settings") }
        .onAppear {
            guard let first = host.firstPage else { return }
            host.firstPage = nil
            page = first
        }
        .task {
            await host.prepare()
            // It may be made only now.
            host.controller?.watchValues(!host.valueViewers.isEmpty)
        }
    }

    private func preset(_ controller: CameraController) -> some View {
        Card {
            SettingsLink(title: "Preset", value: controller.book.active == nil ? "Nessuno" : host.presetTitle) { page = .presets }
            ButtonPair {
                Button("Salva nel preset") { Task { await host.savePreset() } }
                    .buttonStyle(.primary)
                    .disabled(controller.book.active == nil || !controller.book.isModified)
                    .accessibilityIdentifier("settings.savePreset")
                Button("Nuovo preset") { card = .newPreset(host, controller) }
                    .buttonStyle(.ghost)
                    .accessibilityIdentifier("settings.newPreset")
            }
        }
    }

    private func format(_ controller: CameraController) -> some View {
        let lens = controller.capabilities.lens(controller.lensID).map { CameraWords.lens($0.zoom) } ?? ""
        return Card {
            row("Risoluzione", nil) { ResolutionSegments(host: host, controller: controller) }
            Divider().overlay(Palette.border)
            row("FPS", "con \(lens)") { FrameRateSegments(host: host, controller: controller) }
            if let lower = CameraWords.lowerRate(controller) { note(lower) }
        }
        .disabled(host.isRecording)
    }

    /// The ISO of the PRO panel, and the lights of the hall.
    private func light(_ controller: CameraController) -> some View {
        Card {
            row("ISO", nil) {
                Segments(
                    choices: [
                        .init(value: false, title: "Auto", spoken: "ISO automatico"),
                        .init(value: true, title: "Fisso", spoken: "ISO fisso"),
                    ], selected: controller.isFixed(.iso)
                ) { on in Task { await host.setFixed(.iso, on) } }
            }
            // Always there: what is below does not move.
            ManualSlider(host: host, controller: controller, control: .iso)
            let line = host.line(for: .iso)
            if line.isWarning { note(line.text) }
            Divider().overlay(Palette.border)
            SwitchRow(
                title: "Antisfarfallio 50 Hz", detail: "Solo tempi 1/50 e 1/100.",
                isOn: Binding(
                    get: { controller.book.current.antiflicker },
                    set: { on in Task { await host.change { $0.antiflicker = on } } }))
            if case .tooFast? = host.limits?.antiflicker, let text = host.limits?.antiflicker.text { note(text) }
        }
    }

    private func row(_ title: String, _ detail: String?, @ViewBuilder _ control: () -> some View) -> some View {
        let label = VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(Palette.text)
            if let detail { Text(detail).font(.footnote).foregroundStyle(Palette.muted) }
        }
        let control = control()
        return ViewThatFits(in: .horizontal) {
            HStack {
                label.fixedSize()
                Spacer(minLength: 12)
                control
            }
            VStack(alignment: .leading, spacing: 8) {
                label
                control
            }
        }
    }

    @ViewBuilder
    private func stabilization(_ controller: CameraController) -> some View {
        let settings = controller.book.current
        let fps =
            controller.capabilities.resolve(
                wanted: settings.wantedFPS, lens: controller.lensID, resolution: settings.resolution)?.fps ?? 30
        let format = controller.capabilities.format(lens: controller.lensID, resolution: settings.resolution, fps: fps)
        let modes = StabilizationMode.allCases.filter { $0 == .off || format?.stabilization.contains($0) ?? false }
        // What is used when this format lacks the wanted one.
        let used =
            modes.contains(settings.stabilization)
            ? settings.stabilization : format?.fitted(settings, fps: fps) ?? .off
        Card {
            Text("Stabilizzazione").font(.headline).foregroundStyle(Palette.text)
                .accessibilityAddTraits(.isHeader)
            ForEach(modes, id: \.self) { mode in
                Button {
                    Task { await host.change { $0.stabilization = mode } }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(CameraWords.stabilization(mode)).foregroundStyle(Palette.text)
                            Text(CameraWords.stabilizationHelp(mode)).font(.footnote).foregroundStyle(Palette.muted)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: mode == used ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(mode == used ? Palette.yellow : Palette.dim)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(mode == used ? .isSelected : [])
            }
            if fps > 60 {
                note("A \(fps) fps si spegne da sola. Torna a 60 fps o meno.")
            } else if used != settings.stabilization {
                note("«\(CameraWords.stabilization(settings.stabilization))» non c'è con questo obiettivo e questo formato.")
            }
            if host.isRecording { note("Bloccata mentre registri.") }
        }
        .disabled(host.isRecording)
    }

    private func lut(_ controller: CameraController) -> some View {
        Card {
            SettingsLink(title: "LUT", value: controller.lutName(controller.book.current.lutID)) { page = .lut }
            if let warning = host.lutWarning { note("Il LUT \(warning).") }
        }
    }

    private func gallery(_ controller: CameraController) -> some View {
        Card {
            let isForced = !host.model.usesRegia
            SwitchRow(
                title: "Copia in galleria",
                detail: isForced
                    ? "Sempre accesa: la regia non è in uso, i video vanno in galleria."
                    : "Una copia di sicurezza di ogni video.",
                isOn: Binding(
                    get: { controller.copiesToGallery },
                    set: { on in
                        host.setGalleryCopy(on)
                        if !on, !host.waitingForCopy.isEmpty { askToFree() }
                    }))
                .disabled(isForced)
            let isBlocked = host.access != .explain && !host.hasPhotos
            if isForced, host.onlyInApp > 0 { note(CameraWords.onlyInApp(host.onlyInApp)) }
            if controller.copiesToGallery, isBlocked {
                note(
                    isForced
                        ? "Senza il permesso Foto i video restano solo nell'app. Quando lo dai, li copio in galleria."
                        : "Senza il permesso Foto le copie non si fanno e i video restano sul telefono, anche dopo l'invio. "
                        + "Dai il permesso, o spegni la copia.")
                Button("Apri Impostazioni") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.small)
            }
            if !host.waitingForCopy.isEmpty, isBlocked || !controller.copiesToGallery {
                Button(CameraWords.freeButton(host.waitingForCopy.count)) { askToFree() }
                    .buttonStyle(.small)
                    .accessibilityIdentifier("camera.free")
            }
        }
        .confirmationDialog(
            CameraWords.freeTitle(toFree.count), isPresented: $isAskingToFree, titleVisibility: .visible
        ) {
            Button("Cancella dal telefono", role: .destructive) {
                let ids = toFree
                Task { await host.freeWaitingForCopy(ids) }
            }
            Button("Tienili sul telefono", role: .cancel) {}
        } message: {
            Text(CameraWords.freeText(toFree.count))
        }
    }

    private func askToFree() {
        toFree = host.waitingForCopy
        isAskingToFree = true
    }

    private func note(_ text: String) -> some View { SettingsNote(text: text) }
}

extension FormatCapability {
    fileprivate func fitted(_ settings: CameraSettings, fps: Int) -> StabilizationMode {
        settings.fitted(to: self, fps: fps).stabilization
    }
}

/// The gear: the same page over the camera, which stays on.
struct CameraSettingsSheet: View {
    let host: CameraHost

    var body: some View {
        NavigationStack {
            CameraSettingsScreen(host: host)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Fatto") { host.sheet = nil }
                    }
                }
        }
        .tint(Palette.yellow)
    }
}
