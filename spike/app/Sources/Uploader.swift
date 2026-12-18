// M0 spike (T16.2), THROWAWAY: the background URLSession and the jobs.
import Foundation
import UIKit

/// One file being sent, persisted in Application Support/spike/jobs.json.
struct Job: Codable, Sendable, Identifiable {
    var id: String { localId }
    var localId: String
    var serverId: String
    var name: String
    var source: String
    var size: Int64
    var partSize: Int
    var partCount: Int
    var sha256: String
    var partHashes: [String]
    var host: String
    var port: Int
    /// Bumped by «Cambia indirizzo»: tasks of an older epoch are stale.
    var epoch: Int
    var createdAt: Date
    var firstSendAt: Date?
    var lastDoneAt: Date?
    var doneParts: Set<Int>
    var serverStatus: String?

    func partLength(_ part: Int) -> Int64 {
        min(Int64(partSize), size - Int64(part) * Int64(partSize))
    }

    var allSent: Bool { doneParts.count == partCount }
    var finished: Bool { serverStatus == "complete" }
}

/// What the screen shows for a job.
struct JobSnapshot: Sendable, Identifiable {
    var id: String { job.localId }
    let job: Job
    let sentBytes: Int64
    let inFlightTasks: Int
    let mbPerSecond: Double?
}

struct Preparing: Sendable {
    var label: String
    var bytes: Int64
    var total: Int64?
}

struct Counters: Sendable {
    var challengesOK = 0
    var challengesRefused = 0
    var challengesInBackground = 0
    var tasksCreated = 0
    var tasksOK = 0
    var tasksFailed = 0
    var aliveAtLaunch = -1
}

/// `taskDescription` of a part task: `localId|part|epoch`.
struct TaskKey: Sendable, Hashable {
    let localId: String
    let part: Int
    let epoch: Int

    var text: String { "\(localId)|\(part)|\(epoch)" }

    init(localId: String, part: Int, epoch: Int) {
        self.localId = localId
        self.part = part
        self.epoch = epoch
    }

    init?(_ text: String?) {
        guard let pieces = text?.split(separator: "|"), pieces.count == 3, let part = Int(pieces[1]),
            let epoch = Int(pieces[2])
        else { return nil }
        self.init(localId: String(pieces[0]), part: part, epoch: epoch)
    }
}

/// The completion handlers of `handleEventsForBackgroundURLSession`, called on
/// main when iOS has delivered every event of the background session. A LIST:
/// on the simulator iOS called that method several times in a row (5 times in
/// 7 ms) before one `urlSessionDidFinishEvents`; keeping only the last
/// handler would leave the others uncalled.
@MainActor
enum BackgroundCompletion {
    static var handlers: [() -> Void] = []

    static func add(_ handler: @escaping () -> Void) {
        handlers.append(handler)
    }

    static func fire() {
        let pending = handlers
        handlers.removeAll()
        for handler in pending { handler() }
        EventLog.shared.log("bg_completion_called", result: "\(pending.count) handlers called")
    }
}

final class Uploader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = Uploader()
    static let sessionIdentifier = "com.artiomivanov.cutmanai.spike.background"

    private let lock = NSLock()
    private var session: URLSession?
    private var jobs: [String: Job] = [:]
    private var taskBytes: [Int: Int64] = [:]
    private var taskKeys: [Int: TaskKey] = [:]
    private var responseBodies: [Int: Data] = [:]
    private var preparing: Preparing?
    private var counters = Counters()
    private var lastAlive: (count: Int, at: Date)?
    /// 409 retries per part ("localId|part"): the server still holds a dying
    /// connection for that part (seen after «Cambia indirizzo»).
    private var busyRetries: [String: Int] = [:]
    private static let busyRetryDelay: Duration = .seconds(3)
    private static let busyRetryLimit = 5

    private let log = EventLog.shared

    // MARK: start

    /// Creates (or re-attaches to) the background session. Called at every
    /// launch, also when iOS launches the app in the background for it.
    func start() {
        let created: URLSession? = lock.withLock {
            guard session == nil else { return nil }
            loadJobs()
            let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
            config.sessionSendsLaunchEvents = true
            config.isDiscretionary = false
            config.allowsCellularAccess = false
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            queue.name = "spike.background.delegate"
            let newSession = URLSession(configuration: config, delegate: self, delegateQueue: queue)
            session = newSession
            return newSession
        }
        guard let created else { return }
        let config = created.configuration
        log.log(
            "session_created",
            detail: "id=\(Self.sessionIdentifier) maxConnPerHost=\(config.httpMaximumConnectionsPerHost) "
                + "timeoutRequest=\(Int(config.timeoutIntervalForRequest))s "
                + "timeoutResource=\(Int(config.timeoutIntervalForResource))s jobs=\(jobCount)")
        created.getAllTasks { [self] tasks in
            let descriptions = tasks.map { "\($0.taskIdentifier):\($0.taskDescription ?? "?"):\($0.state.rawValue)" }
            lock.withLock {
                counters.aliveAtLaunch = tasks.count
                lastAlive = (tasks.count, Date())
                for task in tasks {
                    if let key = TaskKey(task.taskDescription) { taskKeys[task.taskIdentifier] = key }
                }
            }
            log.log(
                "session_reattached", result: "\(tasks.count) tasks alive",
                detail: descriptions.prefix(40).joined(separator: " "))
        }
    }

    private var backgroundSession: URLSession {
        if let session = lock.withLock({ session }) { return session }
        start()
        return lock.withLock { session! }
    }

    private var jobCount: Int { lock.withLock { jobs.count } }

    // MARK: snapshot for the screen

    func snapshot() -> (
        jobs: [JobSnapshot], preparing: Preparing?, counters: Counters, alive: (count: Int, at: Date)?
    ) {
        lock.withLock {
            let now = Date()
            let list = jobs.values.sorted { $0.createdAt > $1.createdAt }.map { job -> JobSnapshot in
                var sent: Int64 = 0
                for part in job.doneParts { sent += job.partLength(part) }
                var inFlight = 0
                for (task, key) in taskKeys where key.localId == job.localId && key.epoch == job.epoch {
                    if !job.doneParts.contains(key.part) {
                        sent += taskBytes[task] ?? 0
                        inFlight += 1
                    }
                }
                var rate: Double?
                if let first = job.firstSendAt {
                    let end = job.allSent ? (job.lastDoneAt ?? now) : now
                    let seconds = end.timeIntervalSince(first)
                    if seconds > 0.5 { rate = Double(sent) / seconds / 1_000_000 }
                }
                return JobSnapshot(job: job, sentBytes: sent, inFlightTasks: inFlight, mbPerSecond: rate)
            }
            return (list, preparing, counters, lastAlive)
        }
    }

    // MARK: sending

    enum Source: Sendable {
        case synthetic(bytes: Int64)
        case file(URL, name: String, deleteAfter: Bool)
        case asset(localIdentifier: String)
    }

    /// Splits the source into parts, opens the upload on the server, then
    /// enqueues ALL parts at once in the background session.
    func send(_ source: Source, partSize: Int) async {
        let localId = String(UUID().uuidString.prefix(8)).lowercased()
        let host = Settings.host
        let port = Settings.port
        guard !host.isEmpty else {
            log.log("send_refused", result: "no host in settings")
            return
        }
        let label: String
        var total: Int64?
        switch source {
        case .synthetic(let bytes):
            label = "sintetico \(bytes / 1_048_576) MB"
            total = bytes
        case .file(_, let name, _): label = name
        case .asset: label = "video dalla galleria"
        }
        lock.withLock { preparing = Preparing(label: label, bytes: 0, total: total) }
        // The screen stays on while the parts are written: an auto-lock now
        // would suspend the app before any task exists.
        await MainActor.run { UIApplication.shared.isIdleTimerDisabled = true }
        defer { Task { @MainActor in UIApplication.shared.isIdleTimerDisabled = false } }
        let started = Date()
        do {
            let writer = try PartWriter(directory: Paths.partsDir(localId), partSize: partSize)
            let progress = Task.detached { [self] in
                while !Task.isCancelled {
                    let written = writer.bytesWritten
                    lock.withLock { preparing?.bytes = written }
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            defer { progress.cancel() }
            var name = label
            var sourceDetail = ""
            switch source {
            case .synthetic(let bytes):
                name = "sintetico_\(bytes / 1_048_576)MB.bin"
                sourceDetail = "synthetic"
                try await Task.detached { try Producer.synthetic(bytes: bytes, into: writer) }.value
            case .file(let url, let fileName, let deleteAfter):
                name = fileName
                sourceDetail = "picker copy (preferredItemEncoding .current)"
                try await Task.detached { try Producer.file(url, into: writer) }.value
                if deleteAfter { try? FileManager.default.removeItem(at: url) }
            case .asset(let identifier):
                let result = try await Producer.asset(localIdentifier: identifier, into: writer)
                name = result.name
                sourceDetail = result.detail
            }
            let (size, hashes, sha) = try writer.finish()
            guard size > 0 else { throw SourceError.empty }
            let seconds = Date().timeIntervalSince(started)
            log.log(
                "prepared", upload: localId, bytes: size,
                result: "\(hashes.count) parts of \(partSize / 1_048_576) MB",
                detail: "\(name) in \(String(format: "%.1f", seconds)) s; source: \(sourceDetail); sha256=\(sha)")
            lock.withLock { preparing?.label = "apertura sul server" }
            let body: [String: Any] = [
                "name": name, "size": size, "part_size": partSize, "part_count": hashes.count, "sha256": sha,
            ]
            let (status, data) = try await ControlClient.shared.request(
                "POST", host: host, port: port, path: "/u", json: body)
            guard status == 200, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let serverId = object["id"] as? String
            else {
                log.log(
                    "open_failed", upload: localId, http: status,
                    detail: String(decoding: data.prefix(300), as: UTF8.self))
                try? FileManager.default.removeItem(at: Paths.partsDir(localId))
                lock.withLock { preparing = nil }
                return
            }
            let job = Job(
                localId: localId, serverId: serverId, name: name, source: sourceDetail, size: size,
                partSize: partSize, partCount: hashes.count, sha256: sha, partHashes: hashes, host: host,
                port: port, epoch: 0, createdAt: Date(), firstSendAt: nil, lastDoneAt: nil, doneParts: [],
                serverStatus: "receiving")
            lock.withLock {
                jobs[localId] = job
                saveJobs()
                preparing = nil
            }
            log.log("upload_opened", upload: localId, result: "server id \(serverId)", detail: "\(host):\(port)")
            enqueue(job, parts: Array(0..<job.partCount))
        } catch {
            log.log("prepare_failed", upload: localId, error: describe(error), detail: error.localizedDescription)
            try? FileManager.default.removeItem(at: Paths.partsDir(localId))
            lock.withLock { preparing = nil }
        }
    }

    /// Creates one background upload task per part, all at once.
    private func enqueue(_ job: Job, parts: [Int]) {
        let session = backgroundSession
        var created: [Int] = []
        for part in parts {
            let file = Paths.partFile(job.localId, part)
            guard FileManager.default.fileExists(atPath: file.path) else {
                log.log("part_file_missing", upload: job.localId, part: part, result: "cannot resend")
                continue
            }
            guard let url = URL(string: "https://\(job.host):\(job.port)/u/\(job.serverId)/p/\(part)") else {
                log.log("bad_url", upload: job.localId, detail: job.host)
                return
            }
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue(job.partHashes[part], forHTTPHeaderField: "X-Part-SHA256")
            let task = session.uploadTask(with: request, fromFile: file)
            let key = TaskKey(localId: job.localId, part: part, epoch: job.epoch)
            task.taskDescription = key.text
            lock.withLock {
                taskKeys[task.taskIdentifier] = key
                taskBytes[task.taskIdentifier] = 0
                counters.tasksCreated += 1
            }
            task.resume()
            created.append(task.taskIdentifier)
        }
        log.log(
            "enqueued", upload: job.localId, result: "\(created.count) tasks",
            detail: "parts \(Self.ranges(parts)) to \(job.host):\(job.port) epoch \(job.epoch)")
    }

    // MARK: «Riprendi», «Cambia indirizzo», cancel, verify

    /// For every job not complete on the server: asks the server which parts
    /// are missing and enqueues those not already alive in the session.
    func resumeAll(reason: String) async {
        let pending = lock.withLock { jobs.values.filter { !$0.finished } }
        log.log("resume_start", result: "\(pending.count) jobs", detail: reason)
        let tasks = await backgroundSession.allTasks
        for job in pending {
            let alive = Set(
                tasks.compactMap { task -> Int? in
                    guard task.state == .running || task.state == .suspended, let key = TaskKey(task.taskDescription),
                        key.localId == job.localId, key.epoch == job.epoch
                    else { return nil }
                    return key.part
                })
            guard let status = await serverStatus(job) else { continue }
            let missing = Set(status.missing)
            let toSend = missing.subtracting(alive).sorted()
            lock.withLock {
                if var current = jobs[job.localId] {
                    current.doneParts = Set(status.received)
                    current.serverStatus = status.status
                    jobs[job.localId] = current
                    saveJobs()
                }
            }
            for part in status.received {  // delivered: the local copy is no longer needed
                try? FileManager.default.removeItem(at: Paths.partFile(job.localId, part))
            }
            log.log(
                "resume_plan", upload: job.localId,
                result: "server missing \(missing.count), alive \(alive.count), resend \(toSend.count)",
                detail: "resend \(Self.ranges(toSend)); alive \(Self.ranges(alive.sorted())); server \(status.status)")
            let current = lock.withLock { jobs[job.localId] } ?? job
            if !toSend.isEmpty { enqueue(current, parts: toSend) }
        }
    }

    /// Risk 3. Cancels the queued tasks of every unfinished job, points the jobs
    /// at the new address (epoch + 1) and resumes: the server says what is
    /// missing, only that is enqueued again, to the new address.
    func changeAddress(host: String, port: Int) async {
        let old = "\(Settings.host):\(Settings.port)"
        Settings.host = host
        Settings.port = port
        let tasks = await backgroundSession.allTasks
        var cancelled = 0
        lock.withLock {
            for (id, var job) in jobs where !job.finished {
                job.host = host
                job.port = port
                job.epoch += 1
                jobs[id] = job
            }
            saveJobs()
        }
        for task in tasks where TaskKey(task.taskDescription) != nil {
            task.cancel()
            cancelled += 1
        }
        log.log("address_changed", result: "\(cancelled) tasks cancelled", detail: "\(old) -> \(host):\(port)")
        await resumeAll(reason: "address changed")
    }

    /// Cancels every task (what iOS does on a force-quit), keeps the jobs.
    func cancelAllTasks(reason: String) async {
        let tasks = await backgroundSession.allTasks
        for task in tasks { task.cancel() }
        log.log("cancel_all", result: "\(tasks.count) tasks cancelled", detail: reason)
    }

    func countAliveTasks() async {
        let tasks = await backgroundSession.allTasks
        let running = tasks.filter { $0.state == .running }.count
        lock.withLock { lastAlive = (tasks.count, Date()) }
        log.log("alive_tasks", result: "\(tasks.count) tasks (\(running) running)")
    }

    struct ServerStatus: Sendable {
        let received: [Int]
        let missing: [Int]
        let status: String
    }

    func serverStatus(_ job: Job) async -> ServerStatus? {
        let host = lock.withLock { jobs[job.localId]?.host } ?? job.host
        let port = lock.withLock { jobs[job.localId]?.port } ?? job.port
        do {
            let (code, data) = try await ControlClient.shared.request(
                "GET", host: host, port: port, path: "/u/\(job.serverId)")
            guard code == 200, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let received = object["received"] as? [Int], let missing = object["missing"] as? [Int],
                let status = object["status"] as? String
            else {
                log.log("status_failed", upload: job.localId, http: code)
                return nil
            }
            return ServerStatus(received: received, missing: missing, status: status)
        } catch {
            log.log("status_failed", upload: job.localId, error: describe(error))
            return nil
        }
    }

    /// Asks the server for the job's state; while the server is still hashing
    /// the whole file (`verifying`) asks again, every 2 s, for up to 2 minutes.
    func verify(_ localId: String) async {
        guard let job = lock.withLock({ jobs[localId] }) else { return }
        var answer = await serverStatus(job)
        var tries = 0
        while let current = answer, current.status == "verifying", tries < 60 {
            try? await Task.sleep(for: .seconds(2))
            answer = await serverStatus(job)
            tries += 1
        }
        guard let status = answer else { return }
        lock.withLock {
            if var current = jobs[localId] {
                current.serverStatus = status.status
                current.doneParts = Set(status.received)
                jobs[localId] = current
                saveJobs()
            }
        }
        log.log(
            "server_status", upload: localId,
            result: "\(status.status), \(status.received.count)/\(job.partCount) parts",
            detail: status.missing.isEmpty ? "" : "missing \(Self.ranges(status.missing))")
    }

    func delete(_ localId: String) async {
        let tasks = await backgroundSession.allTasks
        for task in tasks where TaskKey(task.taskDescription)?.localId == localId { task.cancel() }
        lock.withLock {
            jobs[localId] = nil
            saveJobs()
        }
        try? FileManager.default.removeItem(at: Paths.partsDir(localId))
        log.log("job_deleted", upload: localId)
    }

    // MARK: URLSession delegate (background queue)

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let decision = Pin.decide(challenge)
        let state = AppStateBox.shared.state
        lock.withLock {
            if decision.disposition == .useCredential {
                counters.challengesOK += 1
            } else {
                counters.challengesRefused += 1
            }
            if state != "active" { counters.challengesInBackground += 1 }
        }
        log.log(
            "challenge_bg", result: decision.result,
            detail: "session-level, \(challenge.protectionSpace.host):\(challenge.protectionSpace.port), "
                + "method \(challenge.protectionSpace.authenticationMethod), app \(state)")
        completionHandler(decision.disposition, decision.credential)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let firstForTask: Bool = lock.withLock {
            let first = (taskBytes[task.taskIdentifier] ?? 0) == 0
            taskBytes[task.taskIdentifier] = totalBytesSent
            if taskKeys[task.taskIdentifier] == nil, let key = TaskKey(task.taskDescription) {
                taskKeys[task.taskIdentifier] = key
            }
            if let key = taskKeys[task.taskIdentifier], var job = jobs[key.localId], job.firstSendAt == nil {
                job.firstSendAt = Date()
                jobs[key.localId] = job
            }
            return first
        }
        if firstForTask {
            let key = TaskKey(task.taskDescription)
            log.log("task_sending", upload: key?.localId ?? "", part: key?.part, task: task.taskIdentifier)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock {
            var body = responseBodies[dataTask.taskIdentifier] ?? Data()
            if body.count < 2048 { body.append(data.prefix(2048 - body.count)) }
            responseBodies[dataTask.taskIdentifier] = body
        }
    }

    func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        let key = TaskKey(task.taskDescription)
        log.log("waiting_connectivity", upload: key?.localId ?? "", part: key?.part, task: task.taskIdentifier)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let key = TaskKey(task.taskDescription)
        let transactions = metrics.transactionMetrics.map { tx -> String in
            let tls = tx.negotiatedTLSProtocolVersion.map { String(format: "0x%04x", $0.rawValue) } ?? "-"
            let remote = tx.remoteAddress.map { "\($0):\(tx.remotePort.map(String.init) ?? "?")" } ?? "-"
            let duration =
                tx.fetchStartDate.flatMap { start in tx.responseEndDate.map { $0.timeIntervalSince(start) } } ?? -1
            return "reused=\(tx.isReusedConnection) remote=\(remote) tls=\(tls) "
                + "sent=\(tx.countOfRequestBodyBytesSent) dur=\(String(format: "%.2f", duration))s "
                + "fetch=\(tx.resourceFetchType.rawValue)"
        }
        log.log(
            "metrics", upload: key?.localId ?? "", part: key?.part, task: task.taskIdentifier,
            detail: "redirects=\(metrics.redirectCount) interval=\(String(format: "%.2f", metrics.taskInterval.duration))s "
                + transactions.joined(separator: " | "))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let http = (task.response as? HTTPURLResponse)?.statusCode
        let key = TaskKey(task.taskDescription)
        let body = lock.withLock { responseBodies.removeValue(forKey: task.taskIdentifier) } ?? Data()
        let bodyText = String(decoding: body.prefix(300), as: UTF8.self)
        guard let key else {
            log.log("task_done_unknown", task: task.taskIdentifier, http: http, error: describe(error))
            return
        }
        let success = error == nil && http.map { (200..<300).contains($0) } == true
        var allSentNow = false
        var stale = false
        lock.withLock {
            taskBytes[task.taskIdentifier] = nil
            taskKeys[task.taskIdentifier] = nil
            if success { counters.tasksOK += 1 } else { counters.tasksFailed += 1 }
            guard var job = jobs[key.localId] else { return }
            stale = key.epoch != job.epoch
            if success {  // also when stale: the server has the part
                let wasAllSent = job.allSent
                job.doneParts.insert(key.part)
                job.lastDoneAt = Date()
                allSentNow = !wasAllSent && job.allSent
                jobs[key.localId] = job
                saveJobs()
            }
        }
        if success {
            try? FileManager.default.removeItem(at: Paths.partFile(key.localId, key.part))
        }
        log.log(
            success ? "part_ok" : "part_failed", upload: key.localId, part: key.part, task: task.taskIdentifier,
            bytes: task.countOfBytesSent, http: http, result: stale ? "stale epoch \(key.epoch)" : "",
            error: describe(error), detail: success ? "" : bodyText)
        if allSentNow {
            log.log("all_parts_sent", upload: key.localId)
            Task { await self.verify(key.localId) }
        }
        if http == 409, !stale {
            retryBusy(key)
        }
    }

    /// 409 = the server is still receiving this part on another (dying)
    /// connection: send it again a little later, a limited number of times.
    private func retryBusy(_ key: TaskKey) {
        let name = "\(key.localId)|\(key.part)"
        let attempt: Int = lock.withLock {
            let next = (busyRetries[name] ?? 0) + 1
            busyRetries[name] = next
            return next
        }
        guard attempt <= Self.busyRetryLimit else {
            log.log("busy_retry_gave_up", upload: key.localId, part: key.part, result: "after \(attempt - 1) tries")
            return
        }
        log.log("busy_retry", upload: key.localId, part: key.part, result: "try \(attempt) in 3 s")
        Task {
            try? await Task.sleep(for: Self.busyRetryDelay)
            guard let job = self.lock.withLock({ self.jobs[key.localId] }), job.epoch == key.epoch,
                !job.doneParts.contains(key.part)
            else { return }
            self.enqueue(job, parts: [key.part])
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        log.log("bg_events_finished")
        Task { @MainActor in BackgroundCompletion.fire() }
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: (any Error)?) {
        log.log("session_invalid", error: describe(error))
    }

    // MARK: persistence (call with the lock held)

    private func loadJobs() {
        guard let data = try? Data(contentsOf: Paths.jobsFile),
            let list = try? JSONDecoder().decode([Job].self, from: data)
        else { return }
        jobs = Dictionary(uniqueKeysWithValues: list.map { ($0.localId, $0) })
    }

    private func saveJobs() {
        do {
            try Paths.makeDirectory(Paths.support)
            let data = try JSONEncoder().encode(Array(jobs.values))
            try data.write(to: Paths.jobsFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            log.log("jobs_save_failed", error: describe(error))
        }
    }

    /// "0-3,7,9-10"
    static func ranges(_ values: [Int]) -> String {
        guard !values.isEmpty else { return "-" }
        var out: [String] = []
        var start = values[0]
        var previous = values[0]
        for value in values.dropFirst() {
            if value == previous + 1 {
                previous = value
                continue
            }
            out.append(start == previous ? "\(start)" : "\(start)-\(previous)")
            start = value
            previous = value
        }
        out.append(start == previous ? "\(start)" : "\(start)-\(previous)")
        return out.joined(separator: ",")
    }
}

/// Foreground requests (open, status, «Prova connessione»): an ephemeral
/// session with the same pin check.
final class ControlClient: NSObject, URLSessionDelegate, @unchecked Sendable {
    static let shared = ControlClient()

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.allowsCellularAccess = false
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()
    private let lock = NSLock()

    func request(
        _ method: String, host: String, port: Int, path: String, json: [String: Any]? = nil
    ) async throws -> (Int, Data) {
        guard let url = URL(string: "https://\(host):\(port)\(path)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let json {
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let session = lock.withLock { self.session }
        let (data, response) = try await session.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let decision = Pin.decide(challenge)
        EventLog.shared.log(
            "challenge_fg", result: decision.result,
            detail: "\(challenge.protectionSpace.host):\(challenge.protectionSpace.port)")
        completionHandler(decision.disposition, decision.credential)
    }
}
