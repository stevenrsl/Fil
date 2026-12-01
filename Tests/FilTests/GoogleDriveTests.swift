import XCTest
@testable import Fil

/// Faux Google : jetons OAuth, API Drive v3 et envois par session, en mémoire.
/// Il garde les règles du vrai Drive qui comptent pour Fil : noms en double permis, corbeille, plages, versions.
private final class FakeGoogleDrive: GoogleDriveTransport, @unchecked Sendable {
    struct Node {
        var id: String
        var name: String
        var mimeType: String
        var parents: [String]
        var data = Data()
        var trashed = false
        var modified: Int
        var shortcut: (id: String, mimeType: String)?
        var revisions = 1
        /// Drive partagé qui le contient.
        var driveId: String?
        /// Partagé avec moi par quelqu'un d'autre, sans être rangé dans mon Drive.
        var sharedWithMe = false
    }

    private let lock = NSLock()
    private var nodes: [String: Node] = [:]
    private var clock = 0
    private var counter = 0
    private var sessions: [String: (existing: String?, name: String?, parent: String?)] = [:]
    private var access: Set<String> = []
    private var drives: [(id: String, name: String)] = []
    private(set) var refreshTokens: Set<String> = []
    private(set) var log: [String] = []
    var email = "moi@gmail.com"
    var rateLimited = 0

    init() {
        nodes["root-id"] = Node(id: "root-id", name: "Mon Drive", mimeType: GoogleDriveItem.folderType, parents: [], modified: 0)
    }

    var requests: [String] { lock.withLock { log } }

    @discardableResult
    func add(_ name: String, in parent: String = "root-id", text: String? = nil, mimeType: String? = nil, shortcut: (String, String)? = nil, sharedWithMe: Bool = false) -> String {
        lock.withLock {
            counter += 1
            clock += 1
            let id = "f\(counter)"
            let type = mimeType ?? (text == nil && shortcut == nil ? GoogleDriveItem.folderType : "text/plain")
            nodes[id] = Node(id: id, name: name, mimeType: type, parents: [parent], data: Data((text ?? "").utf8), modified: clock, shortcut: shortcut.map { (id: $0.0, mimeType: $0.1) }, driveId: driveOf(parent), sharedWithMe: sharedWithMe)
            return id
        }
    }

    /// Un Drive partagé dont je suis membre : son identifiant est aussi celui de son dossier racine.
    @discardableResult
    func addSharedDrive(_ name: String) -> String {
        lock.withLock {
            counter += 1
            let id = "d\(counter)"
            drives.append((id, name))
            return id
        }
    }

    private func driveOf(_ parent: String) -> String? {
        drives.contains { $0.id == parent } ? parent : nodes[parent]?.driveId
    }

    func node(_ id: String) -> Node? { lock.withLock { nodes[id] } }

    func children(of parent: String, includingTrashed: Bool = false) -> [Node] {
        lock.withLock { nodes.values.filter { $0.parents.contains(parent) && (includingTrashed || !$0.trashed) }.sorted { $0.modified > $1.modified } }
    }

    /// Fait expirer tous les jetons d'accès, comme au bout d'une heure.
    func expireAccess() { lock.withLock { access.removeAll() } }
    func revokeRefreshTokens() { lock.withLock { refreshTokens.removeAll() } }
    func grantRefreshToken(_ token: String) { lock.withLock { _ = refreshTokens.insert(token) } }

    // MARK: Transport

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try lock.withLock { try handle(request) }
    }

    func download(_ request: URLRequest, resumingAt offset: Int64, progress: @escaping ProgressHandler) async throws -> (URL, HTTPURLResponse) {
        let (data, response) = try lock.withLock { try handle(request) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("fake-google-\(UUID().uuidString)")
        try data.write(to: file)
        progress((response.statusCode == 206 ? offset : 0) + Int64(data.count))
        return (file, response)
    }

    func upload(_ request: URLRequest, fromFile file: URL, progress: @escaping ProgressHandler) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.httpBody = try Data(contentsOf: file)
        let result = try lock.withLock { try handle(request) }
        progress(Int64(request.httpBody?.count ?? 0))
        return result
    }

    // MARK: Routage

    private func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let method = request.httpMethod ?? "GET"
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let query = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        log.append("\(method) \(url.host ?? "")\(url.path)")

        if url.host == "oauth2.googleapis.com" { return token(request) }
        guard let auth = request.value(forHTTPHeaderField: "Authorization"), auth.hasPrefix("Bearer "),
              access.contains(String(auth.dropFirst(7))) else { return reply(401, ["error": ["code": 401]], url) }
        if rateLimited > 0 {
            rateLimited -= 1
            return reply(403, ["error": ["errors": [["reason": "userRateLimitExceeded"]]]], url)
        }

        if url.host == "upload.fake" {
            guard let session = sessions.removeValue(forKey: url.lastPathComponent) else { return reply(404, [:], url) }
            clock += 1
            let body = request.httpBody ?? Data()
            let id: String
            if let existing = session.existing {
                id = existing
                nodes[id]!.data = body
                nodes[id]!.modified = clock
                nodes[id]!.revisions += 1
            } else {
                counter += 1
                id = "f\(counter)"
                nodes[id] = Node(id: id, name: session.name!, mimeType: request.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream", parents: [session.parent!], data: body, modified: clock, driveId: driveOf(session.parent!))
            }
            return reply(200, json(nodes[id]!), url)
        }

        let path = url.path
        switch (method, path) {
        case ("GET", "/drive/v3/about"):
            return reply(200, ["user": ["emailAddress": email]], url)
        case ("GET", "/drive/v3/files/root"):
            return reply(200, ["id": "root-id"], url)
        case ("GET", "/drive/v3/drives"):
            XCTAssertNil(query["supportsAllDrives"], "drives.list ne prend pas ce paramètre")
            return reply(200, ["drives": drives.map { ["id": $0.id, "name": $0.name] }], url)
        case ("GET", "/drive/v3/files"):
            let q = query["q"] ?? ""
            let parent = Self.capture(#"'((?:[^'\\]|\\.)*)' in parents"#, in: q)
            let shared = q.contains("sharedWithMe = true")
            let name = Self.capture(#"name = '((?:[^'\\]|\\.)*)'"#, in: q)
            // Comme Google : un Drive partagé ne se cherche que si on le demande.
            let corpus = { (node: Node) -> Bool in
                guard let drive = node.driveId else { return true }
                switch query["corpora"] {
                case "allDrives": return true
                case "drive": return query["driveId"] == drive
                default: return false
                }
            }
            let files = nodes.values
                .filter { (parent.map($0.parents.contains) ?? true) && (!shared || $0.sharedWithMe) && corpus($0) && !$0.trashed && (name == nil || $0.name == name) }
                .sorted { $0.modified > $1.modified }
                .map(json)
            return reply(200, ["files": files], url)
        case ("POST", "/drive/v3/files"):
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as! [String: Any]
            counter += 1
            clock += 1
            let id = "f\(counter)"
            let parents = body["parents"] as! [String]
            nodes[id] = Node(id: id, name: body["name"] as! String, mimeType: body["mimeType"] as! String, parents: parents, modified: clock, driveId: driveOf(parents[0]))
            return reply(200, json(nodes[id]!), url)
        case ("POST", "/upload/drive/v3/files"):
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as! [String: Any]
            return openSession(existing: nil, name: body["name"] as? String, parent: (body["parents"] as? [String])?.first, url)
        default:
            break
        }

        let segments = path.split(separator: "/").map(String.init)
        if method == "PATCH", segments.starts(with: ["upload", "drive", "v3", "files"]), segments.count == 5 {
            guard nodes[segments[4]] != nil else { return reply(404, [:], url) }
            return openSession(existing: segments[4], name: nil, parent: nil, url)
        }
        guard segments.starts(with: ["drive", "v3", "files"]), segments.count >= 4, var node = nodes[segments[3]] else {
            return reply(404, ["error": ["message": "File not found"]], url)
        }
        if segments.count == 5, segments[4] == "export" {
            return (Data("export de \(node.name) en \(query["mimeType"] ?? "")".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        if method == "GET", query["alt"] == "media" {
            if let range = request.value(forHTTPHeaderField: "Range"), let start = Int(range.dropFirst(6).dropLast()) {
                let slice = node.data.subdata(in: start..<node.data.count)
                return (slice, HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: ["Content-Range": "bytes \(start)-\(node.data.count - 1)/\(node.data.count)"])!)
            }
            return (node.data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        if method == "GET" {
            var object = json(node)
            object["trashed"] = node.trashed
            return reply(200, object, url)
        }
        if method == "PATCH" {
            let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
            if let name = body["name"] as? String { node.name = name }
            if let trashed = body["trashed"] as? Bool { node.trashed = trashed }
            if let add = query["addParents"], let remove = query["removeParents"] {
                node.parents.removeAll { $0 == remove }
                node.parents.append(add)
                node.driveId = driveOf(add)
            }
            nodes[node.id] = node
            return reply(200, json(node), url)
        }
        return reply(400, [:], url)
    }

    private func openSession(existing: String?, name: String?, parent: String?, _ url: URL) -> (Data, HTTPURLResponse) {
        counter += 1
        let id = "s\(counter)"
        sessions[id] = (existing, name, parent)
        return (Data(), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Location": "https://upload.fake/session/\(id)"])!)
    }

    private func token(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        let form = Dictionary(uniqueKeysWithValues: String(decoding: request.httpBody ?? Data(), as: UTF8.self).split(separator: "&").map {
            let pair = $0.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            return (pair[0], pair.count > 1 ? pair[1] : "")
        })
        counter += 1
        let accessToken = "a\(counter)"
        switch form["grant_type"] {
        case "authorization_code" where form["code"] == "code-ok" && form["code_verifier"]?.isEmpty == false:
            access.insert(accessToken)
            refreshTokens.insert("r\(counter)")
            return reply(200, ["access_token": accessToken, "expires_in": 3599, "refresh_token": "r\(counter)"], request.url!)
        case "refresh_token" where refreshTokens.contains(form["refresh_token"] ?? ""):
            access.insert(accessToken)
            return reply(200, ["access_token": accessToken, "expires_in": 3599], request.url!)
        default:
            return reply(400, ["error": "invalid_grant"], request.url!)
        }
    }

    private func json(_ node: Node) -> [String: Any] {
        var object: [String: Any] = [
            "id": node.id,
            "name": node.name,
            "mimeType": node.shortcut == nil ? node.mimeType : GoogleDriveItem.shortcutType,
            "modifiedTime": Date(timeIntervalSince1970: 1_800_000_000 + Double(node.modified)).formatted(.iso8601)
        ]
        if node.mimeType != GoogleDriveItem.folderType, !node.mimeType.hasPrefix("application/vnd.google-apps."), node.shortcut == nil {
            object["size"] = String(node.data.count)
        }
        if let shortcut = node.shortcut { object["shortcutDetails"] = ["targetId": shortcut.id, "targetMimeType": shortcut.mimeType] }
        if let drive = node.driveId { object["driveId"] = drive }
        return object
    }

    private func reply(_ status: Int, _ object: Any, _ url: URL) -> (Data, HTTPURLResponse) {
        ((try? JSONSerialization.data(withJSONObject: object)) ?? Data(), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let match = text.range(of: pattern, options: .regularExpression) else { return nil }
        let inner = String(text[match])
        let start = inner.firstIndex(of: "'")!, end = inner.lastIndex(of: "'")!
        return String(inner[inner.index(after: start)..<end]).replacingOccurrences(of: "\\'", with: "'").replacingOccurrences(of: "\\\\", with: "\\")
    }
}

/// La page de Google : répond comme si l'utilisateur avait choisi son compte et autorisé Fil.
private final class FakeSignIn: GoogleSignInPresenting, @unchecked Sendable {
    private let lock = NSLock()
    private var _urls: [URL] = []
    var urls: [URL] { lock.withLock { _urls } }

    func present(_ url: URL, callbackScheme: String) async throws -> URL {
        lock.withLock { _urls.append(url) }
        let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value ?? ""
        return URL(string: "\(callbackScheme):/oauth2redirect?code=code-ok&state=\(state)")!
    }
}

private final class SavedTokens: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [String] = []
    var values: [String] { lock.withLock { _values } }
    func save(_ token: String) { lock.withLock { _values.append(token) } }
}

final class GoogleDriveTests: XCTestCase {
    private let client = GoogleOAuthClient(id: "123-abc.apps.googleusercontent.com")!
    private let connection = RemoteConnection(name: "Drive", protocol: .googleDrive, username: "Moi@gmail.com")
    private let myDrive = RemotePath("/Mon Drive")

    private func makeProvider(_ drive: FakeGoogleDrive, signIn: FakeSignIn = FakeSignIn(), saved: SavedTokens = SavedTokens(), refreshToken: String? = nil, freshness: Duration = .seconds(30), path: String = "") -> GoogleDriveProvider {
        var connection = connection
        connection.path = path
        return GoogleDriveProvider(connection: connection, client: client, refreshToken: refreshToken, transport: drive, signIn: signIn, freshness: freshness) { saved.save($0) }
    }

    private func connected(_ drive: FakeGoogleDrive, freshness: Duration = .seconds(30)) async throws -> GoogleDriveProvider {
        let provider = makeProvider(drive, freshness: freshness)
        _ = try await provider.connect()
        return provider
    }

    // MARK: Modèle

    func testModelNeedsAnEmailAndAClientID() {
        let previous = getenv(GoogleOAuthClient.environmentKey).map { String(cString: $0) }
        defer {
            if let previous { setenv(GoogleOAuthClient.environmentKey, previous, 1) } else { unsetenv(GoogleOAuthClient.environmentKey) }
        }
        var drive = RemoteConnection(protocol: .googleDrive)
        XCTAssertFalse(RemoteProtocol.googleDrive.hasServerAddress)
        XCTAssertFalse(RemoteProtocol.googleDrive.asksPassword)
        XCTAssertEqual(drive.port, 0)

        setenv(GoogleOAuthClient.environmentKey, client.id, 1)
        XCTAssertEqual(Readiness.connecting(drive).reasons, ["Ajoute l'adresse e-mail de ton compte Google."])
        drive.username = "moi@gmail.com"
        XCTAssertTrue(Readiness.connecting(drive).isReady)
        XCTAssertEqual(drive.summary, "Google Drive · moi@gmail.com")

        setenv(GoogleOAuthClient.environmentKey, "pas un identifiant", 1)
        XCTAssertEqual(Readiness.connecting(drive).reason, RemoteProtocol.googleDrive.unavailableReason)
        XCTAssertNotNil(RemoteProtocol.googleDrive.unavailableReason)
    }

    func testClientIDGivesTheRedirectGoogleAccepts() {
        XCTAssertNil(GoogleOAuthClient(id: "123-abc"))
        XCTAssertNil(GoogleOAuthClient(id: ".apps.googleusercontent.com"))
        XCTAssertEqual(client.redirectScheme, "com.googleusercontent.apps.123-abc")
        XCTAssertEqual(client.redirectURI, "com.googleusercontent.apps.123-abc:/oauth2redirect")
        XCTAssertEqual(GoogleOAuthClient(id: "  123-abc.apps.googleusercontent.com\n")?.id, client.id)
    }

    // MARK: Autorisation

    func testPKCEChallengeFollowsRFC7636() {
        let pkce = GoogleOAuth.PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: "s")
        XCTAssertEqual(pkce.challenge, "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(GoogleOAuth.PKCE().verifier.count, 43)
    }

    func testAuthorizationURLAndCallback() throws {
        let pkce = GoogleOAuth.PKCE(verifier: "v", state: "état+1")
        let url = GoogleOAuth.authorizationURL(client: client, pkce: pkce, loginHint: "moi+drive@gmail.com")
        let items = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        XCTAssertEqual(url.host, "accounts.google.com")
        XCTAssertEqual(items["code_challenge_method"], "S256")
        XCTAssertEqual(items["code_challenge"], pkce.challenge)
        XCTAssertEqual(items["login_hint"], "moi+drive@gmail.com")
        XCTAssertEqual(items["state"], "état+1")
        XCTAssertEqual(items["redirect_uri"], client.redirectURI)
        XCTAssertEqual(items["scope"], "https://www.googleapis.com/auth/drive")
        XCTAssertFalse(url.absoluteString.contains("+"), "un + non encodé deviendrait une espace")

        XCTAssertEqual(try GoogleOAuth.code(from: URL(string: "x:/r?code=abc&state=s")!, expectedState: "s"), "abc")
        XCTAssertThrowsError(try GoogleOAuth.code(from: URL(string: "x:/r?code=abc&state=autre")!, expectedState: "s"))
        XCTAssertThrowsError(try GoogleOAuth.code(from: URL(string: "x:/r?error=access_denied&state=s")!, expectedState: "s")) { error in
            XCTAssertEqual(error as? ProviderError, .server("L'accès à Google Drive n'a pas été autorisé. Reconnecte-toi pour réessayer."))
        }
    }

    func testFirstConnectionOpensGoogleThenKeepsTheAccess() async throws {
        let drive = FakeGoogleDrive()
        let signIn = FakeSignIn()
        let saved = SavedTokens()
        let provider = makeProvider(drive, signIn: signIn, saved: saved)
        let home = try await provider.connect()
        XCTAssertEqual(home, myDrive)
        XCTAssertEqual(signIn.urls.count, 1)
        XCTAssertEqual(saved.values.count, 1)
        XCTAssertTrue(drive.refreshTokens.contains(saved.values[0]))

        // Le jeton gardé suffit la fois suivante : pas de page.
        let again = makeProvider(drive, signIn: signIn, saved: saved, refreshToken: saved.values[0])
        _ = try await again.connect()
        XCTAssertEqual(signIn.urls.count, 1)

        // Accès retiré chez Google : la page revient, et le nouvel accès remplace l'ancien.
        drive.revokeRefreshTokens()
        let revoked = makeProvider(drive, signIn: signIn, saved: saved, refreshToken: saved.values[0])
        _ = try await revoked.connect()
        XCTAssertEqual(signIn.urls.count, 2)
        XCTAssertEqual(saved.values.count, 2)
    }

    func testAnotherAccountIsRefusedAndNotKept() async throws {
        let drive = FakeGoogleDrive()
        drive.email = "quelquun@gmail.com"
        let saved = SavedTokens()
        let provider = makeProvider(drive, saved: saved)
        do {
            _ = try await provider.connect()
            XCTFail("un autre compte ne doit pas passer")
        } catch let error as ProviderError {
            guard case .server(let message) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("quelquun@gmail.com"))
        }
        XCTAssertTrue(saved.values.isEmpty)
    }

    func testGmailAddressesIgnoreDotsAndCase() {
        XCTAssertTrue(GoogleDriveProvider.sameAccount("ma.adresse@gmail.com", "MaAdresse@googlemail.com"))
        XCTAssertFalse(GoogleDriveProvider.sameAccount("ma.adresse@exemple.fr", "maadresse@exemple.fr"))
        XCTAssertFalse(GoogleDriveProvider.sameAccount("", ""))
    }

    func testDuringATransferNoPageOpens() async throws {
        let drive = FakeGoogleDrive()
        drive.add("a.txt", text: "a")
        let signIn = FakeSignIn()
        let provider = makeProvider(drive, signIn: signIn)
        _ = try await provider.connect()
        drive.expireAccess()
        drive.revokeRefreshTokens()
        do {
            _ = try await provider.list(myDrive)
            XCTFail("un accès retiré doit échouer")
        } catch {
            XCTAssertEqual(error as? ProviderError, .authenticationFailed)
        }
        XCTAssertEqual(signIn.urls.count, 1)
    }

    func testExpiredAccessIsRenewedOnce() async throws {
        let drive = FakeGoogleDrive()
        drive.add("a.txt", text: "a")
        let provider = try await connected(drive)
        drive.expireAccess()
        let files = try await provider.list(myDrive)
        XCTAssertEqual(files.map(\.name), ["a.txt"])
        XCTAssertEqual(drive.requests.filter { $0.hasPrefix("POST oauth2.googleapis.com") }.count, 2)
    }

    // MARK: Espaces

    func testRootHoldsTheThreeSpacesAndFilOpensInMyDrive() async throws {
        let drive = FakeGoogleDrive()
        drive.add("Documents")
        let provider = try await connected(drive)
        let root = try await provider.list(.root)
        XCTAssertEqual(root.map(\.name), ["Mon Drive", "Partagés avec moi", "Drive partagés"])
        XCTAssertTrue(root.allSatisfy { $0.kind == .directory })

        // Un dossier choisi avant les trois espaces était dans Mon Drive.
        XCTAssertEqual(GoogleDriveProvider.startingFolder(""), myDrive)
        XCTAssertEqual(GoogleDriveProvider.startingFolder("/"), myDrive)
        XCTAssertEqual(GoogleDriveProvider.startingFolder("/Documents"), RemotePath("/Mon Drive/Documents"))
        XCTAssertEqual(GoogleDriveProvider.startingFolder("/Partagés avec moi"), RemotePath("/Partagés avec moi"))
        let home = try await makeProvider(drive, path: "/Documents").connect()
        XCTAssertEqual(home, RemotePath("/Mon Drive/Documents"))

        // Rien ne se range ni ne se supprime à la racine.
        do {
            try await provider.makeDirectory(RemotePath("/Nouveau"))
            XCTFail("la racine n'existe pas dans le Drive")
        } catch {
            guard case .server(let reason) = error as? ProviderError else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("ouvre l'un d'eux"))
        }
        do {
            try await provider.delete(root[0])
            XCTFail("Mon Drive ne se supprime pas")
        } catch {
            guard case .server = error as? ProviderError else { return XCTFail("\(error)") }
        }
        try await provider.ensureDirectory(myDrive)
    }

    func testSharedWithMeOpensSharedFoldersAndKeepsTheirOwnersFiles() async throws {
        let drive = FakeGoogleDrive()
        let project = drive.add("Projet commun", in: "leur-drive", sharedWithMe: true)
        drive.add("plan.txt", in: project, text: "le plan")
        drive.add("photo.jpg", in: "leur-drive", text: "jpg", sharedWithMe: true)
        drive.add("à moi.txt", text: "pas partagé")
        let provider = try await connected(drive)
        let shared = RemotePath("/Partagés avec moi")

        let listed = try await provider.list(shared)
        XCTAssertEqual(Set(listed.map(\.name)), ["Projet commun", "photo.jpg"])
        let inside = try await provider.list(shared.appending("Projet commun"))
        XCTAssertEqual(inside.map(\.name), ["plan.txt"])

        // Atteint directement, sans liste : une question par nom suffit.
        let fresh = try await connected(drive)
        let folder = try makeTemporaryFolder()
        let local = folder.appendingPathComponent("plan.txt")
        try await fresh.download(RemoteFile(name: "plan.txt", path: RemotePath("/Partagés avec moi/Projet commun/plan.txt"), kind: .file), to: local, resumingAt: 0) { _ in }
        XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "le plan")

        // Dans un dossier partagé, on dépose comme ailleurs.
        let source = folder.appendingPathComponent("retour.txt")
        try Data("mes notes".utf8).write(to: source)
        try await TransferRunner.replaceFile(source, at: RemotePath("/Partagés avec moi/Projet commun/retour.txt"), via: provider)
        XCTAssertEqual(Set(drive.children(of: project).map(\.name)), ["plan.txt", "retour.txt"])

        // « Partagés avec moi » lui-même ne reçoit rien, et ce qui y est appartient à quelqu'un d'autre.
        do {
            try await provider.upload(source, to: shared.appending("retour.txt"), resumingAt: 0) { _ in }
            XCTFail("rien ne se range directement dans Partagés avec moi")
        } catch {
            guard case .server(let reason) = error as? ProviderError else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("ne reçoit rien"))
        }
        do {
            try await provider.delete(listed.first { $0.name == "photo.jpg" }!)
            XCTFail("seul le propriétaire supprime")
        } catch {
            guard case .server(let reason) = error as? ProviderError else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("seule elle peut le supprimer"))
        }
        do {
            try await provider.move(shared.appending("photo.jpg"), to: RemotePath("/Mon Drive/photo.jpg"))
            XCTFail("un fichier partagé ne sort pas de Partagés avec moi")
        } catch {
            guard case .server = error as? ProviderError else { return XCTFail("\(error)") }
        }

        // Le renommer reste possible.
        try await provider.move(shared.appending("photo.jpg"), to: shared.appending("vacances.jpg"))
        let renamed = try await provider.list(shared)
        XCTAssertEqual(Set(renamed.map(\.name)), ["Projet commun", "vacances.jpg"])
    }

    func testSharedDrivesAreFoldersSearchedOnTheirOwn() async throws {
        let drive = FakeGoogleDrive()
        let team = drive.addSharedDrive("Équipe")
        drive.addSharedDrive("Archives/2026")
        let specs = drive.add("Spécifications", in: team)
        drive.add("v1.txt", in: specs, text: "un")
        drive.add("brouillon.txt", text: "du brouillon")
        let provider = try await connected(drive)
        let drives = RemotePath("/Drive partagés")

        let listed = try await provider.list(drives)
        XCTAssertEqual(listed.map(\.name), ["Archives∕2026", "Équipe"])
        let top = try await provider.list(drives.appending("Équipe"))
        XCTAssertEqual(top.map(\.name), ["Spécifications"])
        let inside = try await provider.list(RemotePath("/Drive partagés/Équipe/Spécifications"))
        XCTAssertEqual(inside.map(\.name), ["v1.txt"])

        // Envoi, dossier et déplacement depuis Mon Drive : comme dans Mon Drive.
        let folder = try makeTemporaryFolder()
        let source = folder.appendingPathComponent("v2.txt")
        try Data("deux".utf8).write(to: source)
        try await TransferRunner.replaceFile(source, at: RemotePath("/Drive partagés/Équipe/Spécifications/v2.txt"), via: provider)
        try await provider.makeDirectory(RemotePath("/Drive partagés/Équipe/Maquettes"))
        try await provider.move(RemotePath("/Mon Drive/brouillon.txt"), to: RemotePath("/Drive partagés/Équipe/Maquettes/brouillon.txt"))
        let mockups = try await provider.list(RemotePath("/Drive partagés/Équipe/Maquettes"))
        XCTAssertEqual(mockups.map(\.name), ["brouillon.txt"])
        let specsNow = try await provider.list(RemotePath("/Drive partagés/Équipe/Spécifications"))
        XCTAssertEqual(Set(specsNow.map(\.name)), ["v1.txt", "v2.txt"])

        // Un Drive partagé ne se crée, ne se renomme ni ne se supprime depuis Fil.
        for attempt in [
            { try await provider.makeDirectory(drives.appending("Nouveau")) },
            { try await provider.delete(listed[1]) },
            { try await provider.move(drives.appending("Équipe"), to: drives.appending("Team")) }
        ] as [() async throws -> Void] {
            do {
                try await attempt()
                XCTFail("un Drive partagé se gère sur le site de Google")
            } catch {
                guard case .server = error as? ProviderError else { return XCTFail("\(error)") }
            }
        }
    }

    // MARK: Correspondance

    func testItemsShownAsFilesFoldersAndExports() {
        func file(_ name: String, _ type: String, size: String? = nil, shortcut: GoogleDriveAPI.File.Shortcut? = nil) -> GoogleDriveAPI.File {
            .init(id: name, name: name, mimeType: type, size: size, modifiedTime: "2026-11-20T22:25:03.120Z", shortcutDetails: shortcut)
        }
        let folder = GoogleDriveAPI.item(from: file("Photos", GoogleDriveItem.folderType))!
        XCTAssertTrue(folder.isFolder)
        XCTAssertNil(folder.size)
        XCTAssertNotNil(folder.modifiedAt)

        XCTAssertEqual(GoogleDriveAPI.item(from: file("a.pdf", "application/pdf", size: "2048"))?.size, 2048)

        let doc = GoogleDriveAPI.item(from: file("Budget", "application/vnd.google-apps.spreadsheet"))!
        XCTAssertEqual(doc.name, "Budget.xlsx")
        XCTAssertNil(doc.size)
        XCTAssertEqual(doc.export?.fileExtension, "xlsx")
        XCTAssertEqual(GoogleDriveAPI.driveName(forDisplayName: "Budget 2027.xlsx", export: doc.export), "Budget 2027")

        XCTAssertNil(GoogleDriveAPI.item(from: file("Sondage", "application/vnd.google-apps.form")))

        let link = GoogleDriveAPI.item(from: file("Raccourci", GoogleDriveItem.shortcutType, shortcut: .init(targetId: "cible", targetMimeType: GoogleDriveItem.folderType)))!
        XCTAssertTrue(link.isFolder)
        XCTAssertTrue(link.isShortcut)
        XCTAssertEqual(link.contentID, "cible")
        XCTAssertEqual(link.id, "Raccourci")

        let slashed = GoogleDriveAPI.item(from: file("2026/11", GoogleDriveItem.folderType))!
        XCTAssertEqual(slashed.name, "2026∕11")
        XCTAssertEqual(GoogleDriveAPI.driveName(forDisplayName: slashed.name, export: nil), "2026/11")
    }

    func testDuplicateNamesAreTellApartAndReachable() async throws {
        let drive = FakeGoogleDrive()
        let older = drive.add("photo.jpg", text: "ancienne")
        let newer = drive.add("photo.jpg", text: "récente!")
        let provider = try await connected(drive)
        let files = try await provider.list(myDrive)
        XCTAssertEqual(Set(files.map(\.name)), ["photo.jpg", "photo (2).jpg"])
        XCTAssertEqual(files.first { $0.name == "photo.jpg" }?.byteCount, Int64("récente!".utf8.count))

        let folder = try makeTemporaryFolder()
        let local = folder.appendingPathComponent("copie")
        try await provider.download(files.first { $0.name == "photo (2).jpg" }!, to: local, resumingAt: 0) { _ in }
        XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "ancienne")
        XCTAssertNotEqual(older, newer)
    }

    // MARK: Fichiers

    func testUploadCreatesThenAddsAVersionWithoutPartFile() async throws {
        let drive = FakeGoogleDrive()
        let docs = drive.add("Documents")
        let provider = try await connected(drive)
        let folder = try makeTemporaryFolder()
        let source = folder.appendingPathComponent("notes.txt")
        try Data("première".utf8).write(to: source)

        try await TransferRunner.replaceFile(source, at: RemotePath("/Mon Drive/Documents/notes.txt"), via: provider)
        let created = try XCTUnwrap(drive.children(of: docs).first)
        XCTAssertEqual(created.name, "notes.txt")
        XCTAssertEqual(String(decoding: created.data, as: UTF8.self), "première")

        try Data("deuxième version".utf8).write(to: source)
        try await TransferRunner.replaceFile(source, at: RemotePath("/Mon Drive/Documents/notes.txt"), via: provider)
        let children = drive.children(of: docs, includingTrashed: true)
        XCTAssertEqual(children.count, 1, "remplacer garde le même fichier, donc son lien de partage")
        XCTAssertEqual(children[0].id, created.id)
        XCTAssertEqual(children[0].revisions, 2)
        XCTAssertEqual(String(decoding: children[0].data, as: UTF8.self), "deuxième version")
        XCTAssertFalse(drive.requests.contains { $0.contains("filpart") })
        let size = try await provider.size(of: RemotePath("/Mon Drive/Documents/notes.txt"))
        XCTAssertEqual(size, Int64("deuxième version".utf8.count))
    }

    func testDownloadResumesWithARangeAndExportsGoogleDocuments() async throws {
        let drive = FakeGoogleDrive()
        drive.add("long.txt", text: "0123456789")
        drive.add("Compte rendu", mimeType: "application/vnd.google-apps.document")
        let provider = try await connected(drive)
        let files = try await provider.list(myDrive)
        let folder = try makeTemporaryFolder()

        let partial = folder.appendingPathComponent("long.txt.filpart")
        try Data("01234".utf8).write(to: partial)
        let seen = SavedTokens()
        try await provider.download(files.first { $0.name == "long.txt" }!, to: partial, resumingAt: 5) { seen.save(String($0)) }
        XCTAssertEqual(try String(contentsOf: partial, encoding: .utf8), "0123456789")
        XCTAssertEqual(seen.values.last, "10")

        let doc = try XCTUnwrap(files.first { $0.name == "Compte rendu.docx" })
        let exported = folder.appendingPathComponent("cr.docx")
        try await provider.download(doc, to: exported, resumingAt: 0) { _ in }
        XCTAssertTrue(try String(contentsOf: exported, encoding: .utf8).contains("wordprocessingml"))
    }

    func testMoveReplacesThenTrashesTheOldFile() async throws {
        let drive = FakeGoogleDrive()
        let archive = drive.add("Archive")
        let old = drive.add("rapport.pdf", in: archive, text: "ancien")
        let new = drive.add("brouillon.pdf", text: "nouveau")
        let provider = try await connected(drive)

        try await provider.move(RemotePath("/Mon Drive/brouillon.pdf"), to: RemotePath("/Mon Drive/Archive/rapport.pdf"))
        XCTAssertEqual(drive.node(new)?.name, "rapport.pdf")
        XCTAssertEqual(drive.node(new)?.parents, [archive])
        XCTAssertEqual(drive.node(old)?.trashed, true)
        let listed = try await provider.list(RemotePath("/Mon Drive/Archive"))
        XCTAssertEqual(listed.map(\.name), ["rapport.pdf"])
        let root = try await provider.list(myDrive)
        XCTAssertEqual(root.map(\.name), ["Archive"])
    }

    func testFoldersAreNeverDoubledAndDeleteUsesTheTrash() async throws {
        let drive = FakeGoogleDrive()
        drive.add("Projets")
        let provider = try await connected(drive)
        do {
            try await provider.makeDirectory(RemotePath("/Mon Drive/Projets"))
            XCTFail("le Drive créerait un second dossier")
        } catch {
            XCTAssertEqual(error as? ProviderError, .alreadyExists("Projets"))
        }
        try await provider.ensureDirectory(RemotePath("/Mon Drive/Projets"))
        try await provider.makeDirectory(RemotePath("/Mon Drive/Projets/2027"))
        let inside = try await provider.list(RemotePath("/Mon Drive/Projets"))
        XCTAssertEqual(inside.map(\.name), ["2027"])

        let folder = try await provider.list(myDrive)[0]
        try await provider.delete(folder)
        let remaining = try await provider.list(myDrive)
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertEqual(drive.children(of: "root-id", includingTrashed: true).first?.trashed, true)
    }

    func testStaleCacheIsReadAgain() async throws {
        let drive = FakeGoogleDrive()
        let first = drive.add("a.txt", text: "un")
        let provider = try await connected(drive, freshness: .zero)
        _ = try await provider.list(myDrive)
        // Supprimé puis recréé ailleurs (le site de Google, un autre Mac) : l'identifiant en cache ne vaut plus.
        _ = try await drive.send({
            var request = URLRequest(url: GoogleDriveAPI.url("files/\(first)"))
            request.httpMethod = "PATCH"
            request.httpBody = GoogleDriveAPI.json(["trashed": true])
            return request
        }().authorized(by: drive))
        drive.add("a.txt", text: "deux")
        let folder = try makeTemporaryFolder()
        let local = folder.appendingPathComponent("a.txt")
        try await provider.download(RemoteFile(name: "a.txt", path: RemotePath("/Mon Drive/a.txt"), kind: .file), to: local, resumingAt: 0) { _ in }
        XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "deux")
        let size = try await provider.size(of: RemotePath("/Mon Drive/a.txt"))
        XCTAssertEqual(size, 4)
    }

    func testRateLimitLetsTheQueueSlowDown() async throws {
        let drive = FakeGoogleDrive()
        let provider = try await connected(drive)
        drive.rateLimited = 1
        do {
            _ = try await provider.list(myDrive)
            XCTFail("la limite doit remonter")
        } catch {
            XCTAssertEqual(error as? ProviderError, .connectionLimit)
            XCTAssertTrue(TransferQueue.isInterruption(error))
        }
    }

    func testErrorsReadAsSentences() {
        func body(_ reason: String) -> Data { GoogleDriveAPI.json(["error": ["errors": [["reason": reason]]]]) }
        XCTAssertEqual(GoogleDriveAPI.error(status: 404, body: Data(), subject: "a"), .notFound("a"))
        XCTAssertEqual(GoogleDriveAPI.error(status: 403, body: body("insufficientFilePermissions"), subject: "a"), .accessDenied("a"))
        XCTAssertEqual(GoogleDriveAPI.error(status: 503, body: Data(), subject: "a"), .connectionLost)
        guard case .server(let full) = GoogleDriveAPI.error(status: 403, body: body("storageQuotaExceeded"), subject: "a") else { return XCTFail() }
        XCTAssertTrue(full.contains("plein"))
    }

    func testQueryLiteralsAndEncoding() {
        XCTAssertEqual(GoogleDriveAPI.literal("l'été \\ 2027"), #"'l\'été \\ 2027'"#)
        XCTAssertEqual(GoogleDriveAPI.formEncoded([("q", "a+b = 'c'&d")]), "q=a%2Bb%20%3D%20%27c%27%26d")
        XCTAssertTrue(GoogleDriveAPI.mayBeAlias("Budget.xlsx"))
        XCTAssertTrue(GoogleDriveAPI.mayBeAlias("photo (2).jpg"))
        XCTAssertTrue(GoogleDriveAPI.mayBeAlias("2026∕11"))
        XCTAssertFalse(GoogleDriveAPI.mayBeAlias("photo.jpg"))
    }
}

private extension URLRequest {
    /// Une requête directe au faux Drive, avec un jeton qu'il accepte.
    func authorized(by drive: FakeGoogleDrive) async throws -> URLRequest {
        var token = URLRequest(url: GoogleOAuth.tokenEndpoint)
        token.httpMethod = "POST"
        drive.grantRefreshToken("test")
        token.httpBody = Data(GoogleDriveAPI.formEncoded([("grant_type", "refresh_token"), ("refresh_token", "test")]).utf8)
        let (data, _) = try await drive.send(token)
        let access = try JSONDecoder().decode([String: String].self, from: data.replacingNumbers())["access_token"]!
        var request = self
        request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        return request
    }
}

private extension Data {
    /// `expires_in` est un nombre : on ne garde que les chaînes pour décoder simplement.
    func replacingNumbers() -> Data {
        let object = (try? JSONSerialization.jsonObject(with: self)) as? [String: Any] ?? [:]
        return GoogleDriveAPI.json(object.compactMapValues { $0 as? String })
    }
}

/// Un serveur HTTP en mémoire pour le vrai transport : le corps arrive en plusieurs morceaux.
private final class ChunkedStub: URLProtocol {
    nonisolated(unsafe) static var body = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Self.body
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": String(body.count)])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for start in stride(from: 0, to: body.count, by: 64 * 1024) {
            client?.urlProtocol(self, didLoad: body.subdata(in: start..<min(start + 64 * 1024, body.count)))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class GoogleTransportTests: XCTestCase {
    private func transport() -> GoogleURLSessionTransport {
        let configuration = GoogleURLSessionTransport.configuration()
        configuration.protocolClasses = [ChunkedStub.self]
        return GoogleURLSessionTransport(configuration: configuration)
    }

    /// La progression arrive pendant le téléchargement, pas seulement à la fin (vu en usage réel : 1,47 Go à « 0 octet »).
    func testDownloadReportsProgressAsBytesArrive() async throws {
        let body = Data((0..<(1 << 20)).map { UInt8($0 % 251) })
        ChunkedStub.body = body
        let seen = SavedTokens()
        let (file, response) = try await transport().download(URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files/x?alt=media")!), resumingAt: 0) { seen.save(String($0)) }
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(try Data(contentsOf: file), body)
        let values = seen.values.compactMap(Int64.init)
        XCTAssertGreaterThan(values.count, 1, "une seule annonce, c'est la fin : rien pendant le transfert")
        XCTAssertTrue(values.contains { $0 > 0 && $0 < Int64(body.count) })
        XCTAssertEqual(values.last, Int64(body.count))
    }

    func testUploadReturnsTheResponseBody() async throws {
        ChunkedStub.body = Data(#"{"id":"f1"}"#.utf8)
        let folder = try makeTemporaryFolder()
        let source = folder.appendingPathComponent("a.txt")
        try Data("contenu".utf8).write(to: source)
        var request = URLRequest(url: URL(string: "https://upload.fake/session/1")!)
        request.httpMethod = "PUT"
        let (data, response) = try await transport().upload(request, fromFile: source) { _ in }
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"id":"f1"}"#)
    }
}

/// Un document Google exporté n'a pas de taille connue d'avance : une fois arrivé, c'est sa vraie taille qui s'affiche.
@MainActor
final class UnknownSizeDownloadTests: XCTestCase {
    func testFinishedDownloadShowsWhatArrived() async throws {
        let provider = MockProvider(files: ["/Compte rendu.docx": "contenu exporté"])
        let queue = TransferQueue()
        let folder = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = queue.download([RemoteFile(name: "Compte rendu.docx", path: RemotePath("/Compte rendu.docx"), kind: .file)], via: provider, into: folder)
        await waitUntil("terminé") { queue.items.first?.state == .done }
        let expected = Int64("contenu exporté".utf8.count)
        XCTAssertEqual(queue.items[0].totalBytes, expected)
        XCTAssertTrue(queue.items[0].phrase(now: .now).contains(Format.bytes(expected)), queue.items[0].phrase(now: .now))
    }
}
