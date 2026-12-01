import Foundation
import UniformTypeIdentifiers

/// Les échanges HTTP avec Google. URLSession en production, un faux Drive en mémoire dans les tests.
protocol GoogleDriveTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// Le corps de la réponse dans un fichier temporaire, à déplacer aussitôt. La progression compte depuis le début
    /// du fichier : une réponse 206 ajoute `offset`.
    func download(_ request: URLRequest, resumingAt offset: Int64, progress: @escaping ProgressHandler) async throws -> (URL, HTTPURLResponse)
    func upload(_ request: URLRequest, fromFile file: URL, progress: @escaping ProgressHandler) async throws -> (Data, HTTPURLResponse)
}

final class GoogleURLSessionTransport: GoogleDriveTransport {
    /// Requêtes courtes, par les méthodes `async` d'URLSession.
    private let session: URLSession
    /// Téléchargements et envois : la progression n'arrive qu'au délégué de session, jamais à un délégué
    /// par tâche (comme pour WebDAV). Sans lui, un fichier de 1,5 Go restait à « 0 octet » jusqu'à la fin.
    private let transferSession: URLSession
    private let relay = GoogleSessionRelay()

    init(configuration: URLSessionConfiguration = GoogleURLSessionTransport.configuration()) {
        session = URLSession(configuration: configuration)
        transferSession = URLSession(configuration: configuration, delegate: relay, delegateQueue: nil)
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        return configuration
    }

    deinit {
        session.finishTasksAndInvalidate()
        transferSession.finishTasksAndInvalidate()
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    func download(_ request: URLRequest, resumingAt offset: Int64, progress: @escaping ProgressHandler) async throws -> (URL, HTTPURLResponse) {
        let result = try await relay.run(transferSession.downloadTask(with: request), offset: offset, progress: progress)
        guard let http = result.response as? HTTPURLResponse, let file = result.file else {
            if let file = result.file { try? FileManager.default.removeItem(at: file) }
            throw URLError(.badServerResponse)
        }
        return (file, http)
    }

    func upload(_ request: URLRequest, fromFile file: URL, progress: @escaping ProgressHandler) async throws -> (Data, HTTPURLResponse) {
        let result = try await relay.run(transferSession.uploadTask(with: request, fromFile: file), offset: 0, progress: progress)
        guard let http = result.response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (result.body, http)
    }
}

/// Délégué de la session des transferts : progression, corps des réponses d'envoi, fichier reçu.
private final class GoogleSessionRelay: NSObject, URLSessionDataDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    struct Result {
        let response: URLResponse
        /// Téléchargement : le corps reçu, déjà sorti du dossier temporaire d'URLSession, quel que soit le statut.
        let file: URL?
        let body: Data
    }

    private struct Pending {
        let continuation: CheckedContinuation<Result, Error>
        let offset: Int64
        let progress: ProgressHandler
        var file: URL?
        var body = Data()
        var moveError: Error?
    }

    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]

    func run(_ task: URLSessionTask, offset: Int64, progress: @escaping ProgressHandler) async throws -> Result {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { pending[task.taskIdentifier] = Pending(continuation: continuation, offset: offset, progress: progress) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let entry = lock.withLock({ pending[downloadTask.taskIdentifier] }) else { return }
        // Une réponse 206 ne contient que la suite : la progression compte depuis le début du fichier.
        let resumed = (downloadTask.response as? HTTPURLResponse)?.statusCode == 206
        entry.progress((resumed ? entry.offset : 0) + totalBytesWritten)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.withLock { pending[task.taskIdentifier]?.progress }?(totalBytesSent)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { pending[dataTask.taskIdentifier]?.body.append(data) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Le fichier temporaire disparaît au retour de cette méthode : on le range tout de suite.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("fil-google-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: kept)
            lock.withLock { pending[downloadTask.taskIdentifier]?.file = kept }
        } catch {
            lock.withLock { pending[downloadTask.taskIdentifier]?.moveError = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let entry = lock.withLock({ pending.removeValue(forKey: task.taskIdentifier) }) else { return }
        let failure: Error? = error ?? entry.moveError ?? (task.response == nil ? URLError(.badServerResponse) : nil)
        if let failure {
            if let file = entry.file { try? FileManager.default.removeItem(at: file) }
            entry.continuation.resume(throwing: (failure as? URLError)?.code == .cancelled ? CancellationError() : failure)
        } else {
            entry.continuation.resume(returning: Result(response: task.response!, file: entry.file, body: entry.body))
        }
    }
}

/// Un fichier ou un dossier du Drive, tel que Fil le montre.
struct GoogleDriveItem: Sendable, Equatable {
    static let folderType = "application/vnd.google-apps.folder"
    static let shortcutType = "application/vnd.google-apps.shortcut"

    /// Identifiant de l'élément lui-même : un raccourci se renomme et se supprime par le sien.
    let id: String
    /// Nom affiché : `/` devient `∕`, un document Google prend l'extension de son export, un doublon prend « (2) ».
    var name: String
    /// Nom réel dans le Drive.
    var driveName: String
    let mimeType: String
    let size: Int64?
    let modifiedAt: Date?
    /// Raccourci : l'élément vers lequel il pointe, qu'on liste et télécharge.
    let targetID: String?
    /// Document Google : format de l'export (Word, Excel, PowerPoint, PDF).
    let export: GoogleDriveAPI.Export?
    /// Drive partagé qui le contient ; `nil` pour Mon Drive et ce qui vient d'un autre compte.
    var driveID: String? = nil

    var contentID: String { targetID ?? id }
    var isFolder: Bool { mimeType == Self.folderType }
    var isShortcut: Bool { targetID != nil }
    /// Dossier inventé par Fil : la racine, « Partagés avec moi », « Drive partagés ». Rien n'y est rangé dans le Drive.
    var isVirtual: Bool { id.hasPrefix(GoogleDriveSpace.virtualPrefix) }

    static func folder(id: String, name: String, driveID: String? = nil) -> GoogleDriveItem {
        GoogleDriveItem(id: id, name: name, driveName: name, mimeType: folderType, size: nil, modifiedAt: nil, targetID: nil, export: nil, driveID: driveID)
    }
}

/// Le Drive n'a pas de dossier commun au-dessus de Mon Drive, des fichiers partagés et des Drive partagés :
/// Fil en fait trois dossiers à sa racine, comme le site de Google Drive.
enum GoogleDriveSpace: CaseIterable {
    case myDrive
    case sharedWithMe
    case sharedDrives

    static let virtualPrefix = "fil:"
    static let topID = "fil:racine"

    var name: String {
        switch self {
        case .myDrive: "Mon Drive"
        case .sharedWithMe: "Partagés avec moi"
        case .sharedDrives: "Drive partagés"
        }
    }

    var path: RemotePath { RemotePath.root.appending(name) }

    /// Mon Drive a un vrai identifiant (`root` pour Google) ; les deux autres n'existent que dans Fil.
    var folderID: String {
        switch self {
        case .myDrive: "root"
        case .sharedWithMe: "fil:partages"
        case .sharedDrives: "fil:drives"
        }
    }

    /// L'espace d'un chemin ; `nil` pour la racine.
    init?(_ path: RemotePath) {
        guard let first = path.components.first, let space = Self.allCases.first(where: { $0.name == first }) else { return nil }
        self = space
    }
}

enum GoogleDriveAPI {
    static let base = "https://www.googleapis.com/drive/v3/"
    static let uploadBase = "https://www.googleapis.com/upload/drive/v3/"
    static let itemFields = "id,name,mimeType,size,modifiedTime,driveId,shortcutDetails(targetId,targetMimeType)"

    struct Export: Sendable, Equatable {
        let mimeType: String
        let fileExtension: String
    }

    /// Les documents Google n'ont pas d'octets à eux : ils partent dans le format bureautique le plus proche.
    /// Les autres types Google (formulaires, sites, cartes…) ne se téléchargent pas et ne sont pas montrés.
    static let exports: [String: Export] = [
        "application/vnd.google-apps.document": Export(mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document", fileExtension: "docx"),
        "application/vnd.google-apps.spreadsheet": Export(mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", fileExtension: "xlsx"),
        "application/vnd.google-apps.presentation": Export(mimeType: "application/vnd.openxmlformats-officedocument.presentationml.presentation", fileExtension: "pptx"),
        "application/vnd.google-apps.drawing": Export(mimeType: "application/pdf", fileExtension: "pdf")
    ]

    struct FileList: Decodable {
        let nextPageToken: String?
        let files: [File]
    }

    struct File: Decodable {
        struct Shortcut: Decodable {
            let targetId: String?
            let targetMimeType: String?
        }
        let id: String
        let name: String
        let mimeType: String
        let size: String?
        let modifiedTime: String?
        let shortcutDetails: Shortcut?
        var driveId: String? = nil
    }

    struct DriveList: Decodable {
        struct Drive: Decodable { let id: String; let name: String }
        let nextPageToken: String?
        let drives: [Drive]
    }

    struct About: Decodable {
        struct User: Decodable { let emailAddress: String? }
        let user: User?
    }

    struct Identifier: Decodable { let id: String }

    // MARK: Correspondance

    /// Un Drive partagé, vu comme un dossier : son identifiant est celui de son dossier racine.
    static func item(from drive: DriveList.Drive) -> GoogleDriveItem {
        var item = GoogleDriveItem.folder(id: drive.id, name: displayName(drive.name), driveID: drive.id)
        item.driveName = drive.name
        return item
    }

    private static func displayName(_ name: String) -> String {
        let shown = name.replacingOccurrences(of: "/", with: "∕")
        return shown.isEmpty || shown == "." || shown == ".." ? "Sans nom" : shown
    }

    static func item(from file: File) -> GoogleDriveItem? {
        var mimeType = file.mimeType
        var targetID: String?
        if mimeType == GoogleDriveItem.shortcutType {
            guard let target = file.shortcutDetails?.targetId, let targetType = file.shortcutDetails?.targetMimeType else { return nil }
            targetID = target
            mimeType = targetType
        }
        var export: Export?
        if mimeType.hasPrefix("application/vnd.google-apps."), mimeType != GoogleDriveItem.folderType {
            guard let known = exports[mimeType] else { return nil }
            export = known
        }
        var name = displayName(file.name)
        if let export, !name.lowercased().hasSuffix("." + export.fileExtension) { name += "." + export.fileExtension }
        return GoogleDriveItem(
            id: file.id,
            name: name,
            driveName: file.name,
            mimeType: mimeType,
            size: export == nil && mimeType != GoogleDriveItem.folderType ? file.size.flatMap(Int64.init) : nil,
            modifiedAt: file.modifiedTime.flatMap(date),
            targetID: targetID,
            export: export,
            driveID: file.driveId
        )
    }

    /// Le Drive accepte deux éléments du même nom dans un dossier ; Fil les distingue. Les éléments arrivent du plus
    /// récent au plus ancien : le plus récent garde le nom, les suivants prennent « nom (2).ext ».
    static func disambiguated(_ items: [GoogleDriveItem]) -> [GoogleDriveItem] {
        var taken = Set<String>()
        return items.map { item in
            var item = item
            if taken.contains(item.name) {
                let (stem, ext) = split(item.name)
                var index = 2
                while taken.contains(stem + " (\(index))" + ext) { index += 1 }
                item.name = stem + " (\(index))" + ext
            }
            taken.insert(item.name)
            return item
        }
    }

    private static func split(_ name: String) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[dot...]))
    }

    /// Un nom affiché qui peut ne pas être le nom réel dans le Drive : il faut lister le dossier pour le retrouver.
    static func mayBeAlias(_ name: String) -> Bool {
        if name.contains("∕") || name == "Sans nom" { return true }
        if exports.values.contains(where: { name.lowercased().hasSuffix("." + $0.fileExtension) }) { return true }
        return name.range(of: #" \(\d+\)(\.[^.]*)?$"#, options: .regularExpression) != nil
    }

    /// Nom à écrire dans le Drive pour un nom affiché donné.
    static func driveName(forDisplayName name: String, export: Export?) -> String {
        var name = name.replacingOccurrences(of: "∕", with: "/")
        if let export, name.lowercased().hasSuffix("." + export.fileExtension) {
            name = String(name.dropLast(export.fileExtension.count + 1))
        }
        return name
    }

    static func date(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }

    static func contentType(forFileNamed name: String) -> String {
        UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    // MARK: Requêtes

    /// Littéral de requête Drive : `'l\'été'`.
    static func literal(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    /// Encodage strict : `+`, `&`, `=` et les espaces ne doivent jamais passer tels quels.
    static func formEncoded(_ fields: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        allowed = allowed.intersection(CharacterSet(charactersIn: "\u{21}"..."\u{7E}"))
        return fields.map { name, value in
            name.addingPercentEncoding(withAllowedCharacters: allowed)! + "=" + value.addingPercentEncoding(withAllowedCharacters: allowed)!
        }.joined(separator: "&")
    }

    /// `allDrives` : les points d'accès aux fichiers acceptent les Drive partagés ; `about` et `export` refusent le paramètre.
    static func url(_ path: String, _ query: [(String, String)] = [], upload: Bool = false, allDrives: Bool = true) -> URL {
        let encoded = formEncoded(query + (allDrives ? [("supportsAllDrives", "true")] : []))
        return URL(string: (upload ? uploadBase : base) + path + "?" + encoded)!
    }

    static func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    // MARK: Erreurs

    /// Les coupures réseau deviennent des erreurs de Fil, pour que la file sache les reprendre.
    static func translatingNetworkErrors<T>(isolation: isolated (any Actor)? = #isolation, _ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw ProviderError.timedOut
            case .cannotFindHost, .dnsLookupFailed: throw ProviderError.hostNotFound("www.googleapis.com")
            case .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost: throw ProviderError.connectionLost
            default: throw error
            }
        }
    }

    /// Une réponse d'erreur du Drive en phrase de Fil.
    static func error(status: Int, body: Data, subject: String) -> ProviderError {
        struct Envelope: Decodable {
            struct Detail: Decodable { let reason: String? }
            struct Body: Decodable { let message: String?; let errors: [Detail]? }
            let error: Body?
        }
        let envelope = try? JSONDecoder().decode(Envelope.self, from: body)
        let reasons = Set(envelope?.error?.errors?.compactMap(\.reason) ?? [])
        switch status {
        case 401: return .authenticationFailed
        case 404: return .notFound(subject)
        case 429: return .connectionLimit
        case 403 where !reasons.isDisjoint(with: ["rateLimitExceeded", "userRateLimitExceeded"]): return .connectionLimit
        case 403 where reasons.contains("storageQuotaExceeded"): return .server("Ton Google Drive est plein : « \(subject) » n'a pas pu être envoyé.")
        case 403 where reasons.contains("cannotDownloadAbusiveFile"): return .server("Google bloque le téléchargement de « \(subject) » : il le juge dangereux.")
        case 403 where reasons.contains("exportSizeLimitExceeded"): return .server("« \(subject) » est trop grand pour que Google l'exporte. Télécharge-le depuis le site de Google Drive.")
        case 403: return .accessDenied(subject)
        case 500...: return .connectionLost
        default:
            return .server(envelope?.error?.message.map { "Google Drive refuse « \(subject) » : \($0)" } ?? "Google Drive a répondu \(status) pour « \(subject) ».")
        }
    }
}

/// Chemins déjà vus et leurs identifiants. Reconstructible : un raté relit le Drive, et le Drive fait foi.
actor GoogleDriveIndex {
    private struct Entry {
        let item: GoogleDriveItem
        let seen: ContinuousClock.Instant
    }

    /// La racine et ses trois espaces : connus d'avance, jamais oubliés.
    private var fixed: [RemotePath: GoogleDriveItem] = Dictionary(uniqueKeysWithValues:
        [(RemotePath.root, GoogleDriveItem.folder(id: GoogleDriveSpace.topID, name: "Google Drive"))]
            + GoogleDriveSpace.allCases.map { ($0.path, GoogleDriveItem.folder(id: $0.folderID, name: $0.name)) }
    )
    private var entries: [RemotePath: Entry] = [:]

    func setMyDrive(id: String) {
        fixed[GoogleDriveSpace.myDrive.path] = GoogleDriveItem.folder(id: id, name: GoogleDriveSpace.myDrive.name)
    }

    /// `maxAge` : au-delà, l'entrée ne sert plus. Le Drive sert encore un fichier mis à la corbeille ailleurs :
    /// un identifiant trop vieux pourrait livrer l'ancien contenu d'un chemin réécrit depuis.
    func item(at path: RemotePath, maxAge: Duration? = nil) -> GoogleDriveItem? {
        if let item = fixed[path] { return item }
        guard let entry = entries[path] else { return nil }
        if let maxAge, ContinuousClock.now - entry.seen > maxAge { return nil }
        return entry.item
    }

    /// Un dossier relu : ses enfants remplacent ceux qu'on croyait connaître.
    func replaceChildren(of directory: RemotePath, with items: [GoogleDriveItem]) {
        entries = entries.filter { $0.key.parent != directory }
        let now = ContinuousClock.now
        for item in items { entries[directory.appending(item.name)] = Entry(item: item, seen: now) }
    }

    func set(_ item: GoogleDriveItem, at path: RemotePath) {
        entries[path] = Entry(item: item, seen: .now)
    }

    /// Oublie ce chemin et tout ce qu'il contenait.
    func remove(_ path: RemotePath) {
        entries = entries.filter { !$0.key.hasPrefix(path) }
    }

    func move(_ source: RemotePath, to destination: RemotePath, as item: GoogleDriveItem) {
        var moved: [RemotePath: Entry] = [:]
        for (path, entry) in entries where path.hasPrefix(source) && path != source {
            moved[RemotePath(destination.value + path.value.dropFirst(source.value.count))] = entry
        }
        remove(source)
        remove(destination)
        entries.merge(moved) { _, new in new }
        entries[destination] = Entry(item: item, seen: .now)
    }
}
