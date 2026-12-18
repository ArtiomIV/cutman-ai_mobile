// M0 spike (T16.2), THROWAWAY: the three screens. Minimal styling.
import Photos
import PhotosUI
import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            SendView().tabItem { Label("Invio", systemImage: "arrow.up.circle") }
            LogView().tabItem { Label("Registro", systemImage: "list.bullet.rectangle") }
            SettingsView().tabItem { Label("Impostazioni", systemImage: "gearshape") }
        }
    }
}

// MARK: - Invio

struct SendView: View {
    @AppStorage(SettingsKey.partMB) private var partMB = 64
    @AppStorage(SettingsKey.syntheticMB) private var syntheticMB = 2048
    @State private var pickerItem: PhotosPickerItem?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let snapshot = Uploader.shared.snapshot()
                Form {
                    Section("Pezzi") {
                        Picker("Dimensione pezzo", selection: $partMB) {
                            Text("16 MB").tag(16)
                            Text("64 MB").tag(64)
                            Text("128 MB").tag(128)
                        }
                        .pickerStyle(.segmented)
                    }
                    Section("Sorgente") {
                        PhotosPicker(
                            selection: $pickerItem, matching: .videos, preferredItemEncoding: .current,
                            photoLibrary: .shared()
                        ) {
                            Label("Scegli un video dalla galleria", systemImage: "film")
                        }
                        .disabled(busy || snapshot.preparing != nil)
                        Picker("File sintetico", selection: $syntheticMB) {
                            Text("100 MB").tag(100)
                            Text("500 MB").tag(500)
                            Text("1 GB").tag(1024)
                            Text("2 GB").tag(2048)
                            Text("4 GB").tag(4096)
                        }
                        Button("Genera e invia il file sintetico") {
                            let bytes = Int64(syntheticMB) * 1_048_576
                            let part = partMB * 1_048_576
                            Task { await Uploader.shared.send(.synthetic(bytes: bytes), partSize: part) }
                        }
                        .disabled(busy || snapshot.preparing != nil)
                    }
                    if let preparing = snapshot.preparing {
                        Section("Preparazione") {
                            Text(preparing.label)
                            if let total = preparing.total, total > 0 {
                                ProgressView(value: Double(preparing.bytes), total: Double(total))
                            }
                            Text("\(EventLog.mb(preparing.bytes)) scritti in pezzi").font(.caption)
                        }
                    }
                    Section {
                        Button("Riprendi (chiede al server i pezzi mancanti)") {
                            Task { await Uploader.shared.resumeAll(reason: "button") }
                        }
                        Button("Conta i task vivi nella sessione") {
                            Task { await Uploader.shared.countAliveTasks() }
                        }
                        Button("Annulla tutti i task (come una chiusura forzata)", role: .destructive) {
                            Task { await Uploader.shared.cancelAllTasks(reason: "button") }
                        }
                        Button("Termina il processo (exit, come un arresto del sistema)", role: .destructive) {
                            EventLog.shared.log("exit", detail: "button")
                            exit(0)
                        }
                    } header: {
                        Text("Azioni")
                    } footer: {
                        if let alive = snapshot.alive {
                            Text(
                                "Task vivi: \(alive.count) (alle \(alive.at.formatted(date: .omitted, time: .standard)))"
                            )
                        }
                    }
                    Section("Contatori") {
                        let c = snapshot.counters
                        Text("Sfide TLS: \(c.challengesOK) ok, \(c.challengesRefused) rifiutate, \(c.challengesInBackground) con l'app non attiva")
                        Text("Task: \(c.tasksCreated) creati, \(c.tasksOK) ok, \(c.tasksFailed) falliti; vivi all'avvio: \(c.aliveAtLaunch)")
                    }
                    Section("Invii") {
                        if snapshot.jobs.isEmpty { Text("Nessun invio").foregroundStyle(.secondary) }
                        ForEach(snapshot.jobs) { item in
                            JobRow(item: item)
                        }
                    }
                }
            }
            .navigationTitle("CutMan Prova")
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            pickerItem = nil
            busy = true
            Task {
                await sendPicked(item)
                busy = false
            }
        }
    }

    /// The original resource through PhotoKit when the library permission
    /// allows it; otherwise the picker's own copy (encoding `.current`).
    private func sendPicked(_ item: PhotosPickerItem) async {
        let part = partMB * 1_048_576
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        EventLog.shared.log(
            "picked", result: "library access \(status.rawValue)",
            detail: "identifier \(item.itemIdentifier == nil ? "none" : "yes"), types \(item.supportedContentTypes.map(\.identifier))")
        if let identifier = item.itemIdentifier, status == .authorized || status == .limited,
            PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject != nil
        {
            await Uploader.shared.send(.asset(localIdentifier: identifier), partSize: part)
            return
        }
        do {
            guard let movie = try await item.loadTransferable(type: PickedMovie.self) else {
                EventLog.shared.log("pick_failed", result: "no file")
                return
            }
            await Uploader.shared.send(
                .file(movie.url, name: movie.url.lastPathComponent, deleteAfter: true), partSize: part)
        } catch {
            EventLog.shared.log("pick_failed", error: describe(error))
        }
    }
}

struct JobRow: View {
    let item: JobSnapshot

    var body: some View {
        let job = item.job
        VStack(alignment: .leading, spacing: 4) {
            Text(job.name).font(.headline)
            Text("\(EventLog.mb(job.size)) in \(job.partCount) pezzi da \(job.partSize / 1_048_576) MB · \(job.host):\(String(job.port)) · epoca \(job.epoch)")
                .font(.caption)
            ProgressView(value: Double(item.sentBytes), total: Double(max(job.size, 1)))
            Text(
                "Pezzi confermati \(job.doneParts.count)/\(job.partCount) · in volo \(item.inFlightTasks) · "
                    + (item.mbPerSecond.map { String(format: "%.2f MB/s", $0) } ?? "-")
            )
            .font(.caption)
            Text("Server: \(job.serverStatus ?? "?") · id \(job.serverId)").font(.caption)
                .foregroundStyle(job.finished ? .green : .primary)
            HStack {
                Button("Verifica sul server") { Task { await Uploader.shared.verify(job.localId) } }
                Spacer()
                Button("Elimina", role: .destructive) { Task { await Uploader.shared.delete(job.localId) } }
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
    }
}

// MARK: - Registro

struct LogView: View {
    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                List(EventLog.shared.recent(500)) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(entry.time.formatted(date: .omitted, time: .standard)) · \(entry.state)")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text(entry.text).font(.caption.monospaced())
                    }
                }
            }
            .navigationTitle("Registro (\(EventLog.shared.count))")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Svuota", role: .destructive) { EventLog.shared.clear() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink("Esporta", item: EventLog.shared.fileURL)
                }
            }
        }
    }
}

// MARK: - Impostazioni

struct SettingsView: View {
    @AppStorage(SettingsKey.host) private var host = ""
    @AppStorage(SettingsKey.port) private var port = 8711
    @AppStorage(SettingsKey.pin) private var pin = ""
    @State private var newHost = ""
    @State private var newPort = ""
    @State private var result = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Indirizzo (IP o nome.local)", text: $host)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    TextField("Porta", value: $port, format: .number.grouping(.never)).keyboardType(.numberPad)
                    TextField("Impronta (pin, 43 caratteri)", text: $pin, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().font(.caption.monospaced())
                    Button("Incolla riga del server (cutmanprova://…)") {
                        guard let text = UIPasteboard.general.string, let line = Settings.parseServerLine(text) else {
                            result = "Negli appunti non c'è una riga cutmanprova:// valida"
                            return
                        }
                        host = line.host
                        port = line.port
                        pin = line.pin
                        result = "Impostato \(line.host):\(line.port)"
                        EventLog.shared.log("settings_pasted", detail: "\(line.host):\(line.port) pin \(line.pin.prefix(8))...")
                    }
                } header: {
                    Text("Server")
                } footer: {
                    Text("Le modifiche valgono subito per le nuove richieste. I pezzi già in coda restano sull'indirizzo di prima: per spostarli usa «Cambia indirizzo».")
                }
                Section {
                    Button("Prova connessione") {
                        result = "Prova in corso…"
                        Task { result = await ConnectionTest.run() }
                    }
                    if !result.isEmpty { Text(result).font(.callout) }
                }
                Section {
                    TextField("Nuovo indirizzo", text: $newHost)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    TextField("Nuova porta (vuoto = uguale)", text: $newPort).keyboardType(.numberPad)
                    Button("Cambia indirizzo e rimetti in coda") {
                        let target = newHost.trimmingCharacters(in: .whitespaces)
                        guard !target.isEmpty else { return }
                        let targetPort = Int(newPort) ?? port
                        result = "Cambio indirizzo in corso…"
                        Task {
                            await Uploader.shared.changeAddress(host: target, port: targetPort)
                            host = target
                            port = targetPort
                            result = "Indirizzo cambiato in \(target):\(targetPort) (vedi Registro)"
                        }
                    }
                } header: {
                    Text("Cambia indirizzo (rischio 3)")
                } footer: {
                    Text("Annulla i pezzi in coda verso l'indirizzo vecchio, chiede al server (al nuovo indirizzo) quali mancano e rimette in coda solo quelli.")
                }
                Section("Informazioni") {
                    Text("Avvio \(EventLog.shared.launchId)")
                    Text("Registro: Documents/spike-events.csv (anche nell'app File)").font(.caption)
                }
            }
            .navigationTitle("Impostazioni")
        }
    }
}
