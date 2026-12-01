import Foundation
import Observation

/// Effets système autour de la file : garder le Mac éveillé, prévenir quand tout est fini.
/// Derrière un protocole pour que les tests n'empêchent pas la veille ni n'envoient de notification.
@MainActor
protocol TransferActivity: AnyObject {
    /// Le premier transfert démarre alors que la file était au repos.
    func began()
    /// La file vient de se vider. `outcome` est `nil` quand il n'y a rien à dire.
    func ended(_ outcome: TransferBatchOutcome?)
}

/// File des transferts : quelques-uns à la fois, les autres attendent leur tour.
/// Un transfert garde son fournisseur : il continue même si l'on quitte la connexion.
@MainActor @Observable
final class TransferQueue {
    private(set) var items: [TransferItem] = []
    let maxConcurrent: Int
    /// Attentes entre les essais d'un fichier coupé, avant de faire échouer le transfert. Vide : échec à la première coupure.
    let retryDelays: [Duration]
    @ObservationIgnored weak var activity: (any TransferActivity)?

    /// Transferts lancés depuis que la file s'est mise en route : ce dont parle la notification de fin.
    @ObservationIgnored private var batch: [UUID] = []
    @ObservationIgnored private var wasActive = false

    @ObservationIgnored private var jobs: [UUID: Job] = [:]
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    /// Transferts qu'on coupe pour les reprendre aussitôt depuis leur partiel (« Relancer »).
    @ObservationIgnored private var restarting: Set<UUID> = []

    struct Job {
        enum Source {
            case remote(RemoteFile, folder: URL)
            case local(URL, directory: RemotePath)
        }
        let provider: any RemoteFileProvider
        let source: Source
        /// Ce qui a déjà été écrit : c'est lui qui permet de reprendre après une coupure.
        let ledger = TransferLedger()
        let onFinish: (@MainActor () -> Void)?
        /// Téléchargement promis à une autre application (glisser vers le Finder) : elle attend le
        /// fichier final ou l'échec, une seule fois. Il n'est pas relancé : personne ne l'attendrait plus.
        var promise: (@MainActor (Result<URL, Error>) -> Void)? = nil
        /// Reste vrai une fois la promesse tenue.
        var isPromised = false
    }

    init(maxConcurrent: Int = 2, retryDelays: [Duration] = TransferRunner.standardRetries) {
        self.maxConcurrent = maxConcurrent
        self.retryDelays = retryDelays
    }

    var activeCount: Int { items.filter(\.isActive).count }
    var hasActive: Bool { items.contains(where: \.isActive) }
    var hasFinished: Bool { items.contains { !$0.isActive } }

    /// « 2 en cours · 3,2 Mo/s » ou « Tout est terminé ».
    func summary(now: Date) -> String {
        let running = items.filter { $0.state == .running }
        let waiting = items.filter { $0.state == .waiting || $0.state == .preparing }.count
        let failed = items.filter { if case .failed = $0.state { true } else { false } }.count
        var parts: [String] = []
        if !running.isEmpty { parts.append("\(Format.count(running.count)) en cours") }
        if waiting > 0 { parts.append("\(Format.count(waiting)) en attente") }
        let stalled = running.filter { $0.stalledFor(now: now) != nil }.count
        let rate = running.filter { $0.stalledFor(now: now) == nil }.compactMap { $0.rate(now: now) }.reduce(0, +)
        if rate > 0 { parts.append(Format.rate(rate)) }
        if stalled > 0 { parts.append(stalled == 1 ? "1 n'avance plus" : "\(Format.count(stalled)) n'avancent plus") }
        if failed > 0 { parts.append(Format.plural(failed, "échec", "échecs")) }
        return parts.isEmpty ? "Tout est terminé" : parts.joined(separator: " · ")
    }

    // MARK: Ajouter

    @discardableResult
    func download(_ files: [RemoteFile], via provider: any RemoteFileProvider, into folder: URL) -> [UUID] {
        files.map { enqueueDownload($0, via: provider, into: folder, promise: nil) }
    }

    /// Télécharge `file` dans `folder` et rend le chemin obtenu (ou l'échec) à `promise`.
    @discardableResult
    func download(_ file: RemoteFile, via provider: any RemoteFileProvider, into folder: URL, promise: @escaping @MainActor (Result<URL, Error>) -> Void) -> UUID {
        enqueueDownload(file, via: provider, into: folder, promise: promise)
    }

    private func enqueueDownload(_ file: RemoteFile, via provider: any RemoteFileProvider, into folder: URL, promise: (@MainActor (Result<URL, Error>) -> Void)?) -> UUID {
        let item = TransferItem(
            direction: .download,
            name: file.name,
            isFolder: file.isDirectory,
            connectionName: provider.connection.name,
            remotePath: file.path,
            localURL: folder,
            totalBytes: file.byteCount
        )
        enqueue(item, Job(provider: provider, source: .remote(file, folder: folder), onFinish: nil, promise: promise, isPromised: promise != nil))
        return item.id
    }

    func upload(_ urls: [URL], into directory: RemotePath, via provider: any RemoteFileProvider, onFinish: (@MainActor () -> Void)? = nil) {
        for url in urls {
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let size = isFolder ? nil : (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            let item = TransferItem(
                direction: .upload,
                name: LocalNaming.remoteName(for: url),
                isFolder: isFolder,
                connectionName: provider.connection.name,
                remotePath: directory.appending(LocalNaming.remoteName(for: url)),
                localURL: url,
                totalBytes: size
            )
            enqueue(item, Job(provider: provider, source: .local(url, directory: directory), onFinish: onFinish))
        }
    }

    // MARK: Piloter

    func cancel(_ id: UUID) {
        // Annuler pendant une relance l'emporte : personne ne doit reprendre ce que l'utilisateur vient d'abandonner.
        restarting.remove(id)
        if let task = tasks[id] {
            task.cancel()
        } else if let index = items.firstIndex(where: { $0.id == id }), items[index].isActive {
            // Pas encore parti : rien à nettoyer, et il reste possible de le relancer.
            items[index].state = .cancelled
            items[index].finishedAt = .now
            keepPromise(id, .cancelled)
            updateActivity()
        }
    }

    func cancelAll() {
        for item in items where item.isActive { cancel(item.id) }
    }

    /// Relance un transfert interrompu. Il reprend où il s'était arrêté quand c'est sûr, sinon il recommence.
    func retry(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), !items[index].isActive, let job = jobs[id], !job.isPromised else { return }
        items[index].state = .waiting
        items[index].transferredBytes = 0
        items[index].completedFiles = 0
        items[index].startedAt = nil
        items[index].finishedAt = nil
        items[index].resumedFrom = nil
        items[index].resumeNote = nil
        items[index].notice = nil
        items[index].reconnecting = false
        items[index].lastProgressAt = nil
        if items[index].direction == .download, case .remote(_, let folder) = jobs[id]?.source {
            items[index].localURL = folder
        }
        if !batch.contains(id) { batch.append(id) }
        pump()
        updateActivity()
    }

    /// Coupe un transfert qui n'avance plus et le reprend aussitôt depuis son partiel, sans rien effacer.
    /// Ne fait rien pour un transfert qui avance, qui attend, ou qu'une autre application attend.
    func restart(_ id: UUID, now: Date = .now) {
        guard canRestart(id, now: now) else { return }
        restarting.insert(id)
        tasks[id]?.cancel()
    }

    /// Vrai pour un transfert en cours dont rien n'avance depuis `TransferItem.stallDelay`.
    func canRestart(_ id: UUID, now: Date) -> Bool {
        guard let item = items.first(where: { $0.id == id }), item.stalledFor(now: now) != nil,
              tasks[id] != nil, let job = jobs[id], !job.isPromised, !restarting.contains(id) else { return false }
        return true
    }

    /// Un transfert en cours touche-t-il `path` (ou ce qu'il contient, ou le dossier qui le contient) sur cette connexion ?
    /// Renommer ce chemin ferait échouer le transfert avec « n'existe pas ».
    func activeTransfer(touching path: RemotePath, on connectionID: UUID) -> TransferItem? {
        items.first { item in
            item.isActive && jobs[item.id]?.provider.connection.id == connectionID
                && (item.remotePath.hasPrefix(path) || path.hasPrefix(item.remotePath))
        }
    }

    func canRetry(_ id: UUID) -> Bool {
        guard let item = items.first(where: { $0.id == id }), let job = jobs[id], !job.isPromised else { return false }
        switch item.state {
        case .failed, .cancelled: return true
        default: return false
        }
    }

    /// Retire les transferts terminés. Les échecs abandonnés emportent leurs fichiers partiels.
    func clearFinished() {
        let finished = items.filter { !$0.isActive }.map(\.id)
        items.removeAll { !$0.isActive }
        for id in finished {
            if let job = jobs[id] { discard(job) }
            jobs[id] = nil
        }
    }

    /// Fin de session : les partiels locaux des transferts non terminés ne survivent pas à Fil,
    /// puisque la reprise n'est valable que dans la session qui les a écrits.
    func removeLocalPartials() {
        jobs.values.forEach { $0.ledger.removeLocalPartials() }
    }

    // MARK: Exécution

    private func enqueue(_ item: TransferItem, _ job: Job) {
        items.append(item)
        jobs[item.id] = job
        batch.append(item.id)
        pump()
        updateActivity()
    }

    /// Prévient `activity` quand la file passe du repos au travail, et inversement.
    private func updateActivity() {
        let active = hasActive
        guard active != wasActive else { return }
        wasActive = active
        if active {
            activity?.began()
        } else {
            // Un glisser vers le Finder a sa propre progression là-bas : il ne compte pas ici.
            let finished = batch.compactMap { id in items.first { $0.id == id && jobs[id]?.isPromised != true } }
            batch = []
            activity?.ended(TransferBatchOutcome.of(finished))
        }
    }

    private func pump() {
        var running = tasks.count
        for item in items where item.state == .waiting && running < maxConcurrent {
            start(item.id)
            running += 1
        }
    }

    private func start(_ id: UUID) {
        guard let job = jobs[id], let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = items[index].isFolder ? .preparing : .running
        items[index].startedAt = .now
        items[index].lastProgressAt = .now
        let report = TransferReport { [weak self] event in
            Task { @MainActor in self?.apply(event, to: id) }
        }
        let retries = retryDelays
        tasks[id] = Task { [weak self] in
            let outcome: TransferItem.State
            var resumable = false
            do {
                switch job.source {
                case .remote(let file, let folder):
                    try await TransferRunner.download(file, into: folder, via: job.provider, ledger: job.ledger, report: report, retries: retries)
                case .local(let url, let directory):
                    try await TransferRunner.upload(url, into: directory, via: job.provider, ledger: job.ledger, report: report, retries: retries)
                }
                outcome = .done
            } catch is CancellationError {
                outcome = .cancelled
            } catch {
                if Task.isCancelled {
                    outcome = .cancelled
                } else {
                    outcome = .failed(ReadableError.message(for: error))
                    resumable = Self.isInterruption(error)
                }
            }
            self?.finish(id, outcome, resumable: resumable)
        }
    }

    /// Une coupure laisse un partiel valable ; un refus du serveur, non.
    nonisolated static func isInterruption(_ error: Error) -> Bool {
        if let provider = error as? ProviderError { return provider.isInterruption }
        if let url = error as? URLError {
            switch url.code {
            case .networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed: return true
            default: return false
            }
        }
        return false
    }

    private func finish(_ id: UUID, _ state: TransferItem.State, resumable: Bool) {
        // Coupé pour être relancé : le partiel reste valable, et le transfert repart tout de suite.
        let relaunch = state == .cancelled && restarting.remove(id) != nil
        let resumable = resumable || relaunch
        tasks[id] = nil
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].state = state
            items[index].finishedAt = .now
            if state == .done, items[index].totalBytes != nil || items[index].transferredBytes > 0 {
                // Taille inconnue d'avance (un document Google exporté) : ce qui est arrivé fait foi.
                let total = max(items[index].totalBytes ?? 0, items[index].transferredBytes)
                items[index].totalBytes = total
                items[index].transferredBytes = total
            }
            items[index].resumeNote = (state != .done && resumable) ? resumeNote(for: items[index], ledger: jobs[id]?.ledger) : nil
        }
        if let job = jobs[id] {
            if state == .done {
                job.ledger.reset()
            } else if !resumable {
                discard(job)
            }
        }
        if state == .done { jobs[id]?.onFinish?() }
        keepPromise(id, state)
        if relaunch {
            retry(id)
            return
        }
        pump()
        updateActivity()
    }

    /// Rend à l'application qui attend le fichier final, ou la raison de l'échec. Une seule fois.
    private func keepPromise(_ id: UUID, _ state: TransferItem.State) {
        guard let promise = jobs[id]?.promise else { return }
        jobs[id]?.promise = nil
        switch state {
        case .done:
            if let url = items.first(where: { $0.id == id })?.localURL {
                promise(.success(url))
            } else {
                promise(.failure(ProviderError.connectionLost))
            }
        case .failed(let reason):
            promise(.failure(ProviderError.server(reason)))
        default:
            promise(.failure(CancellationError()))
        }
    }

    /// Efface les fichiers partiels d'un transfert qu'on ne reprendra pas.
    private func discard(_ job: Job) {
        let leftovers = job.ledger.takeLeftovers()
        guard !leftovers.isEmpty else { return }
        let provider = job.provider
        Task.detached(priority: .utility) {
            await TransferRunner.discard(leftovers, via: provider)
        }
    }

    private func resumeNote(for item: TransferItem, ledger: TransferLedger?) -> String? {
        guard ledger?.hasProgress == true else { return nil }
        if item.isFolder, item.completedFiles > 0 { return "Réessayer reprend après \(Format.files(item.completedFiles))." }
        if item.transferredBytes > 0 { return "Réessayer reprend vers \(Format.bytes(item.transferredBytes))." }
        return "Réessayer reprend là où il s'est arrêté."
    }

    private func apply(_ event: TransferEvent, to id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].isActive else { return }
        if event.isProgress(comparedTo: items[index]) {
            items[index].lastProgressAt = .now
            items[index].reconnecting = false
        }
        switch event {
        case .inventory(let files):
            items[index].fileCount = files
        case .planned(let bytes, let files):
            items[index].totalBytes = bytes
            items[index].fileCount = files
            items[index].state = .running
            items[index].startedAt = .now
        case .bytes(let bytes):
            items[index].transferredBytes = max(items[index].transferredBytes, bytes)
        case .resumed(let bytes):
            items[index].resumedFrom = bytes
            items[index].transferredBytes = max(items[index].transferredBytes, bytes)
        case .fileCompleted(let count):
            items[index].completedFiles = max(items[index].completedFiles, count)
        case .destination(let url):
            items[index].localURL = url
        case .warning(let text):
            items[index].notice = text
        case .reconnecting:
            items[index].reconnecting = true
        }
    }
}

private extension TransferEvent {
    /// Ce qui prouve que le transfert vit encore. Un compteur d'octets qui ne monte pas n'en est pas.
    func isProgress(comparedTo item: TransferItem) -> Bool {
        switch self {
        case .bytes(let bytes), .resumed(let bytes): bytes > item.transferredBytes
        case .fileCompleted(let count): count > item.completedFiles
        case .inventory, .planned: true
        case .destination, .warning, .reconnecting: false
        }
    }
}
