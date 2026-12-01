import Foundation

/// Google Drive par son API REST. Le Drive range ses fichiers par identifiant, et deux fichiers peuvent y porter
/// le même nom : [`GoogleDriveIndex`] fait le lien avec les chemins de Fil, et relit le Drive dès qu'il doute.
/// À la racine, trois dossiers ([`GoogleDriveSpace`]) : Mon Drive, Partagés avec moi, Drive partagés.
final class GoogleDriveProvider: RemoteFileProvider {
    let connection: RemoteConnection
    let parallelFiles = 4
    let canResumeUploads = false
    /// Un envoi au Drive n'apparaît qu'une fois complet, et remplacer un fichier en fait une nouvelle version
    /// (même lien de partage, historique gardé) : pas de `.filpart` à renommer.
    let uploadsAtomically = true

    private let transport: any GoogleDriveTransport
    private let credentials: GoogleCredentials
    private let index = GoogleDriveIndex()
    /// Âge au-delà duquel le fichier visé par un transfert, une suppression ou un renommage est recherché à nouveau.
    /// Les dossiers parents, eux, gardent leur identifiant : un dossier ne change pas d'identité en route.
    private let freshness: Duration

    init(
        connection: RemoteConnection,
        client: GoogleOAuthClient,
        refreshToken: String?,
        transport: any GoogleDriveTransport = GoogleURLSessionTransport(),
        signIn: any GoogleSignInPresenting,
        freshness: Duration = .seconds(30),
        saveRefreshToken: @escaping @Sendable (String) throws -> Void
    ) {
        self.connection = connection
        self.transport = transport
        self.freshness = freshness
        self.credentials = GoogleCredentials(
            client: client,
            loginHint: connection.username.trimmingCharacters(in: .whitespacesAndNewlines),
            refreshToken: refreshToken,
            transport: transport,
            signIn: signIn,
            save: saveRefreshToken
        )
    }

    // MARK: Session

    func connect() async throws -> RemotePath {
        try await credentials.prepare()
        let (rootData, _) = try await send("GET", GoogleDriveAPI.url("files/root", [("fields", "id")]), subject: GoogleDriveSpace.myDrive.name)
        await index.setMyDrive(id: try decode(GoogleDriveAPI.Identifier.self, rootData).id)

        let (aboutData, _) = try await send("GET", GoogleDriveAPI.url("about", [("fields", "user(emailAddress)")], allDrives: false), subject: "ton compte")
        let email = try decode(GoogleDriveAPI.About.self, aboutData).user?.emailAddress ?? ""
        let expected = connection.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.sameAccount(email, expected) else {
            if await credentials.discardUnsaved() {
                throw ProviderError.server("Tu as autorisé le compte « \(email) », mais cette connexion est celle de « \(expected) ». Reconnecte-toi et choisis le bon compte, ou corrige l'e-mail.")
            }
            throw ProviderError.server("L'accès enregistré est celui du compte « \(email) », pas de « \(expected) ». Corrige l'e-mail, ou oublie l'accès pour autoriser l'autre compte.")
        }
        try await credentials.persist()

        let start = Self.startingFolder(connection.path)
        guard let folder = try await lookup(start), folder.isFolder else { throw ProviderError.notFound(start.value) }
        return start
    }

    /// Sans dossier choisi, Fil s'ouvre dans Mon Drive. Un chemin qui ne commence pas par l'un des trois espaces
    /// vient d'avant eux (Mon Drive était la racine) : il est rangé dans Mon Drive.
    static func startingFolder(_ configured: String) -> RemotePath {
        let path = RemotePath(configured.trimmingCharacters(in: .whitespacesAndNewlines))
        if GoogleDriveSpace(path) != nil { return path }
        return RemotePath(GoogleDriveSpace.myDrive.path.value + path.value)
    }

    /// Gmail ignore les points de l'identifiant : `ma.adresse@gmail.com` est `maadresse@gmail.com`.
    static func sameAccount(_ a: String, _ b: String) -> Bool {
        func canonical(_ address: String) -> String {
            let lower = address.lowercased()
            guard let at = lower.lastIndex(of: "@") else { return lower }
            let local = lower[..<at], domain = lower[lower.index(after: at)...]
            guard domain == "gmail.com" || domain == "googlemail.com" else { return lower }
            return local.replacingOccurrences(of: ".", with: "") + "@gmail.com"
        }
        return !a.isEmpty && canonical(a) == canonical(b)
    }

    // MARK: Lecture

    func list(_ directory: RemotePath) async throws -> [RemoteFile] {
        if directory.isRoot {
            return GoogleDriveSpace.allCases.map { RemoteFile(name: $0.name, path: $0.path, kind: .directory) }
        }
        return try await withItem(directory) { folder in
            guard folder.isFolder else { throw ProviderError.notFound(directory.name) }
            return try await self.listChildren(of: directory, folder: folder).map { Self.file(for: $0, in: directory) }
        }
    }

    func size(of path: RemotePath) async throws -> Int64? {
        // Le cache ne fait pas foi : la taille se relit chez Google.
        guard let item = try await lookup(path, fresh: true), !item.isVirtual else { return nil }
        let url = GoogleDriveAPI.url("files/\(item.id)", [("fields", GoogleDriveAPI.itemFields + ",trashed")])
        let (data, response) = try await authorized { token in try await self.transport.send(Self.request("GET", url, token: token)) }
        struct Trashed: Decodable { let trashed: Bool? }
        if response.statusCode == 404 || (try? JSONDecoder().decode(Trashed.self, from: data))?.trashed == true {
            await index.remove(path)
            return try await lookup(path)?.size
        }
        guard (200..<300).contains(response.statusCode) else { throw GoogleDriveAPI.error(status: response.statusCode, body: data, subject: path.name) }
        return try GoogleDriveAPI.item(from: decode(GoogleDriveAPI.File.self, data))?.size
    }

    func download(_ file: RemoteFile, to destination: URL, resumingAt offset: Int64, progress: @escaping ProgressHandler) async throws {
        try await withItem(file.path) { item in
            guard !item.isFolder else { throw ProviderError.notFound(file.name) }
            try await self.download(item, name: file.name, to: destination, resumingAt: offset, progress: progress)
        }
    }

    private func download(_ item: GoogleDriveItem, name: String, to destination: URL, resumingAt requested: Int64, progress: @escaping ProgressHandler) async throws {
        // Un export se refait en entier : Google ne donne pas de plage d'un document converti.
        let offset = item.export == nil ? requested : 0
        let url = item.export.map { GoogleDriveAPI.url("files/\(item.contentID)/export", [("mimeType", $0.mimeType)], allDrives: false) }
            ?? GoogleDriveAPI.url("files/\(item.contentID)", [("alt", "media")])
        let (location, response) = try await authorized { token in
            var request = Self.request("GET", url, token: token)
            if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
            let result = try await self.transport.download(request, resumingAt: offset, progress: progress)
            if result.1.statusCode == 401 { try? FileManager.default.removeItem(at: result.0) }
            return result
        }
        defer { try? FileManager.default.removeItem(at: location) }
        guard (200..<300).contains(response.statusCode) else {
            throw GoogleDriveAPI.error(status: response.statusCode, body: (try? Data(contentsOf: location)) ?? Data(), subject: name)
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if response.statusCode == 206, offset > 0 {
            // La suite n'est valable que si elle commence exactement là où on s'est arrêté ; sinon, on repart de zéro.
            guard WebDAVSessionRelay.contentRangeStart(response) == offset else {
                return try await download(item, name: name, to: destination, resumingAt: 0, progress: progress)
            }
            try Self.append(location, to: destination, after: offset)
        } else {
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.moveItem(at: location, to: destination)
        }
        if let size = LocalFile.size(of: destination) { progress(size) }
    }

    private static func append(_ source: URL, to destination: URL, after offset: Int64) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try output.truncate(atOffset: UInt64(offset))
        try output.seek(toOffset: UInt64(offset))
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }
    }

    // MARK: Écriture

    func upload(_ source: URL, to destination: RemotePath, resumingAt offset: Int64, progress: @escaping ProgressHandler) async throws {
        let parent = try await placingFolder(destination.parent ?? .root)
        let existing = try await lookup(destination, fresh: true)
        if let existing {
            if existing.isFolder { throw ProviderError.alreadyExists(destination.name) }
            if existing.export != nil || existing.isShortcut {
                throw ProviderError.server("« \(destination.name) » est un document Google ou un raccourci : Fil ne le remplace pas. Renomme le fichier à envoyer.")
            }
        }

        let size = LocalFile.size(of: source) ?? 0
        let contentType = GoogleDriveAPI.contentType(forFileNamed: destination.name)
        let fields = [("uploadType", "resumable"), ("fields", GoogleDriveAPI.itemFields)]
        // Un fichier déjà là reçoit une nouvelle version ; sinon, il naît dans son dossier une fois tout reçu.
        let (method, url, metadata): (String, URL, [String: Any]) = existing.map {
            ("PATCH", GoogleDriveAPI.url("files/\($0.id)", fields, upload: true), [:])
        } ?? ("POST", GoogleDriveAPI.url("files", fields, upload: true), [
            "name": GoogleDriveAPI.driveName(forDisplayName: destination.name, export: nil),
            "parents": [parent.contentID]
        ])
        let (_, session) = try await send(method, url, body: GoogleDriveAPI.json(metadata), headers: [
            "X-Upload-Content-Type": contentType,
            "X-Upload-Content-Length": String(size)
        ], subject: destination.name)
        guard let location = session.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:)) else {
            throw ProviderError.server("Google Drive n'a pas ouvert d'envoi pour « \(destination.name) ».")
        }

        let (data, response) = try await authorized { token in
            var request = Self.request("PUT", location, token: token)
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            return try await self.transport.upload(request, fromFile: source, progress: progress)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw GoogleDriveAPI.error(status: response.statusCode, body: data, subject: destination.name)
        }
        guard var item = GoogleDriveAPI.item(from: try decode(GoogleDriveAPI.File.self, data)) else {
            throw ProviderError.server("Google Drive a converti « \(destination.name) » en document Google.")
        }
        // Rien n'est publié sans contrôle : un fichier arrivé incomplet est signalé.
        if let received = item.size, received != size {
            throw ProviderError.incomplete(name: destination.name, received: received, expected: size)
        }
        progress(size)
        item.name = destination.name
        await index.set(item, at: destination)
    }

    func move(_ source: RemotePath, to destination: RemotePath) async throws {
        if let reason = Self.refusalToChange(source) { throw ProviderError.server(reason) }
        try await withItem(source) { item in
            let fromPath = source.parent ?? .root, toPath = destination.parent ?? .root
            let from = try await self.resolve(fromPath)
            let to: GoogleDriveItem
            if fromPath == toPath {
                // Un renommage sur place, même dans « Partagés avec moi ».
                to = from
            } else {
                if from.isVirtual {
                    throw ProviderError.server("« \(source.name) » est partagé avec toi : Fil peut le renommer, pas le sortir de « \(GoogleDriveSpace.sharedWithMe.name) ». Copie-le plutôt.")
                }
                to = try await self.placingFolder(toPath)
            }
            let replaced = try await self.lookup(destination, fresh: true)
            if replaced?.id == item.id { return }
            if replaced?.isFolder == true { throw ProviderError.alreadyExists(destination.name) }

            let name = GoogleDriveAPI.driveName(forDisplayName: destination.name, export: item.export)
            var query = [("fields", GoogleDriveAPI.itemFields)]
            if from.contentID != to.contentID {
                query += [("addParents", to.contentID), ("removeParents", from.contentID)]
            }
            _ = try await self.send("PATCH", GoogleDriveAPI.url("files/\(item.id)", query), body: GoogleDriveAPI.json(["name": name]), subject: source.name)
            var moved = item
            moved.name = destination.name
            moved.driveName = name
            // Le Drive garderait les deux : l'ancien part à la corbeille, une fois le nouveau en place.
            if let replaced { try? await self.trash(replaced, subject: destination.name) }
            await self.index.move(source, to: destination, as: moved)
        }
    }

    func makeDirectory(_ path: RemotePath) async throws {
        let parent = try await placingFolder(path.parent ?? .root)
        // Le Drive créerait un second dossier du même nom.
        if try await lookup(path, fresh: true) != nil { throw ProviderError.alreadyExists(path.name) }
        let (data, _) = try await send("POST", GoogleDriveAPI.url("files", [("fields", GoogleDriveAPI.itemFields)]), body: GoogleDriveAPI.json([
            "name": GoogleDriveAPI.driveName(forDisplayName: path.name, export: nil),
            "mimeType": GoogleDriveItem.folderType,
            "parents": [parent.contentID]
        ]), subject: path.name)
        if var item = GoogleDriveAPI.item(from: try decode(GoogleDriveAPI.File.self, data)) {
            item.name = path.name
            await index.set(item, at: path)
        }
    }

    /// Dans la corbeille de Google Drive, d'où l'on peut le récupérer pendant trente jours.
    func delete(_ file: RemoteFile) async throws {
        if let reason = Self.refusalToChange(file.path) { throw ProviderError.server(reason) }
        if file.path.parent == GoogleDriveSpace.sharedWithMe.path {
            throw ProviderError.server("« \(file.name) » appartient à la personne qui l'a partagé : seule elle peut le supprimer. Fil n'y touche pas.")
        }
        try await withItem(file.path) { item in
            try await self.trash(item, subject: file.name)
            await self.index.remove(file.path)
        }
    }

    private func trash(_ item: GoogleDriveItem, subject: String) async throws {
        _ = try await send("PATCH", GoogleDriveAPI.url("files/\(item.id)", [("fields", "id")]), body: GoogleDriveAPI.json(["trashed": true]), subject: subject)
    }

    // MARK: Espaces

    /// Le dossier où ranger un nouvel élément. Les dossiers inventés par Fil n'existent pas dans le Drive : rien n'y entre.
    private func placingFolder(_ path: RemotePath) async throws -> GoogleDriveItem {
        let folder = try await resolve(path)
        guard folder.isFolder else { throw ProviderError.notFound(path.name) }
        switch folder.id {
        case GoogleDriveSpace.topID:
            throw ProviderError.server("La racine de Google Drive ne contient que Mon Drive, Partagés avec moi et Drive partagés : ouvre l'un d'eux pour y déposer.")
        case GoogleDriveSpace.sharedWithMe.folderID:
            throw ProviderError.server("« \(GoogleDriveSpace.sharedWithMe.name) » ne reçoit rien directement : dépose dans un dossier partagé avec toi, ou dans Mon Drive.")
        case GoogleDriveSpace.sharedDrives.folderID:
            throw ProviderError.server("Fil ne crée pas de Drive partagé : ouvre l'un d'eux pour y déposer.")
        default:
            return folder
        }
    }

    /// Les trois espaces et les Drive partagés eux-mêmes ne se renomment ni ne se suppriment depuis Fil.
    static func refusalToChange(_ path: RemotePath) -> String? {
        if path.components.count <= 1 {
            return "« \(path.isRoot ? "Google Drive" : path.name) » fait partie de Google Drive : Fil ne le renomme ni ne le supprime."
        }
        if path.parent == GoogleDriveSpace.sharedDrives.path {
            return "Fil ne renomme ni ne supprime un Drive partagé : fais-le depuis le site de Google Drive."
        }
        return nil
    }

    // MARK: Chemins

    /// L'élément à ce chemin, `nil` s'il n'existe pas. Un raté relit le Drive : jamais de « absent » tiré du cache.
    private func lookup(_ path: RemotePath, fresh: Bool = false) async throws -> GoogleDriveItem? {
        if let cached = await index.item(at: path, maxAge: fresh ? freshness : nil) { return cached }
        guard let parentPath = path.parent, let parent = try await lookup(parentPath), parent.isFolder else { return nil }
        if !GoogleDriveAPI.mayBeAlias(path.name), let scope = Self.childrenQuery(of: parent, at: parentPath) {
            // Une seule question au Drive plutôt que tout le dossier : un envoi de mille fichiers n'en relit aucun.
            let found = try await query("\(scope.q) and name = \(GoogleDriveAPI.literal(path.name)) and trashed = false", corpora: scope.corpora, subject: path.name)
            guard let item = found.first(where: { $0.name == path.name }) else { return nil }
            await index.set(item, at: path)
            return item
        }
        _ = try await listChildren(of: parentPath, folder: parent)
        return await index.item(at: path)
    }

    private func resolve(_ path: RemotePath, fresh: Bool = false) async throws -> GoogleDriveItem {
        guard let item = try await lookup(path, fresh: fresh) else { throw ProviderError.notFound(path.isRoot ? "Google Drive" : path.name) }
        return item
    }

    /// Une fois, si le Drive dit « introuvable » pour un identifiant gardé en cache : on oublie et on relit.
    private func withItem<T: Sendable>(_ path: RemotePath, _ body: @Sendable (GoogleDriveItem) async throws -> T) async throws -> T {
        let cached = await index.item(at: path, maxAge: freshness) != nil
        do {
            return try await body(resolve(path, fresh: true))
        } catch ProviderError.notFound(_) where cached && !path.isRoot {
            await index.remove(path)
            return try await body(resolve(path, fresh: true))
        }
    }

    private func listChildren(of directory: RemotePath, folder: GoogleDriveItem) async throws -> [GoogleDriveItem] {
        let found: [GoogleDriveItem]
        if let scope = Self.childrenQuery(of: folder, at: directory) {
            found = try await query("\(scope.q) and trashed = false", corpora: scope.corpora, subject: directory.name)
        } else if folder.id == GoogleDriveSpace.sharedDrives.folderID {
            found = try await sharedDrives()
        } else {
            found = []
        }
        let items = GoogleDriveAPI.disambiguated(found)
        await index.replaceChildren(of: directory, with: items)
        return items
    }

    /// Ce qui désigne les enfants d'un dossier dans une requête `files`, et où les chercher.
    /// Google cherche par défaut dans Mon Drive et les fichiers partagés ; un Drive partagé se cherche à part.
    static func childrenQuery(of folder: GoogleDriveItem, at path: RemotePath) -> (q: String, corpora: [(String, String)])? {
        switch folder.id {
        case GoogleDriveSpace.topID, GoogleDriveSpace.sharedDrives.folderID:
            return nil
        case GoogleDriveSpace.sharedWithMe.folderID:
            return ("sharedWithMe = true", [])
        default:
            let q = "\(GoogleDriveAPI.literal(folder.contentID)) in parents"
            if let drive = folder.driveID, !folder.isShortcut, GoogleDriveSpace(path) == .sharedDrives {
                return (q, [("corpora", "drive"), ("driveId", drive)])
            }
            // Un dossier d'un Drive partagé atteint par un partage ou un raccourci : le Drive dont il vient n'est pas forcément le nôtre.
            if folder.driveID != nil || folder.isShortcut { return (q, [("corpora", "allDrives")]) }
            return (q, [])
        }
    }

    private func sharedDrives() async throws -> [GoogleDriveItem] {
        var drives: [GoogleDriveItem] = []
        var pageToken: String?
        repeat {
            try Task.checkCancellation()
            var parameters = [("pageSize", "100"), ("fields", "nextPageToken,drives(id,name)")]
            if let pageToken { parameters.append(("pageToken", pageToken)) }
            let (data, _) = try await send("GET", GoogleDriveAPI.url("drives", parameters, allDrives: false), subject: GoogleDriveSpace.sharedDrives.name)
            let page = try decode(GoogleDriveAPI.DriveList.self, data)
            drives += page.drives.map(GoogleDriveAPI.item(from:))
            pageToken = page.nextPageToken
        } while pageToken != nil
        return drives.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func query(_ q: String, corpora: [(String, String)], subject: String) async throws -> [GoogleDriveItem] {
        var items: [GoogleDriveItem] = []
        var pageToken: String?
        repeat {
            try Task.checkCancellation()
            var parameters = [
                ("q", q),
                ("fields", "nextPageToken,files(\(GoogleDriveAPI.itemFields))"),
                ("pageSize", "1000"),
                ("orderBy", "modifiedTime desc"),
                ("includeItemsFromAllDrives", "true")
            ] + corpora
            if let pageToken { parameters.append(("pageToken", pageToken)) }
            let (data, _) = try await send("GET", GoogleDriveAPI.url("files", parameters), subject: subject)
            let page = try decode(GoogleDriveAPI.FileList.self, data)
            items += page.files.compactMap(GoogleDriveAPI.item(from:))
            pageToken = page.nextPageToken
        } while pageToken != nil
        return items
    }

    static func file(for item: GoogleDriveItem, in directory: RemotePath) -> RemoteFile {
        RemoteFile(
            name: item.name,
            path: directory.appending(item.name),
            kind: item.isFolder ? .directory : .file,
            byteCount: item.size,
            modifiedAt: item.modifiedAt,
            isSymbolicLink: item.isShortcut
        )
    }

    // MARK: Requêtes

    private static func request(_ method: String, _ url: URL, token: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// Requête courte : jeton, un nouvel essai si Google l'a refusé, puis contrôle du statut.
    private func send(_ method: String, _ url: URL, body: Data? = nil, headers: [String: String] = [:], subject: String) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await authorized { token in
            var request = Self.request(method, url, token: token)
            if let body {
                request.httpBody = body
                request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            }
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            return try await self.transport.send(request)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw GoogleDriveAPI.error(status: response.statusCode, body: data, subject: subject)
        }
        return (data, response)
    }

    /// Un jeton refusé (expiré plus tôt que prévu, retiré) est renouvelé une fois.
    private func authorized<T: Sendable>(_ perform: @Sendable (String) async throws -> (T, HTTPURLResponse)) async throws -> (T, HTTPURLResponse) {
        let token = try await credentials.accessToken()
        let first = try await GoogleDriveAPI.translatingNetworkErrors { try await perform(token) }
        guard first.1.statusCode == 401 else { return first }
        await credentials.invalidate(token)
        let renewed = try await credentials.accessToken()
        return try await GoogleDriveAPI.translatingNetworkErrors { try await perform(renewed) }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw ProviderError.server("Réponse de Google Drive illisible.")
        }
    }
}
