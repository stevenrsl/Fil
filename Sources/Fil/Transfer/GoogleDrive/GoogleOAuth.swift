import CryptoKit
import Foundation

/// OAuth 2.0 pour une application installée : code d'autorisation + PKCE, sans secret client.
/// Fil ne voit jamais le mot de passe Google ; il garde seulement le jeton de renouvellement, dans le trousseau.
enum GoogleOAuth {
    /// Accès complet au Drive : un client de transferts doit voir tous les fichiers, pas seulement ceux qu'il a créés.
    static let scope = "https://www.googleapis.com/auth/drive"
    static let authorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!

    struct PKCE: Sendable {
        let verifier: String
        let state: String

        init(verifier: String = PKCE.random(), state: String = PKCE.random()) {
            self.verifier = verifier
            self.state = state
        }

        /// RFC 7636 : `BASE64URL(SHA256(verifier))`.
        var challenge: String { Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

        static func random() -> String {
            var generator = SystemRandomNumberGenerator()
            return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
        }

        static func base64URL(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
    }

    struct Tokens: Sendable, Equatable {
        let accessToken: String
        let expiresAt: Date
        let refreshToken: String?
    }

    enum Failure: Error, Equatable {
        /// Le jeton de renouvellement ne vaut plus : accès retiré, mot de passe changé, ou sept jours passés
        /// pour un projet Google resté « en test ».
        case revoked
    }

    static func authorizationURL(client: GoogleOAuthClient, pkce: PKCE, loginHint: String) -> URL {
        var components = URLComponents(url: authorizationEndpoint, resolvingAgainstBaseURL: false)!
        components.percentEncodedQuery = GoogleDriveAPI.formEncoded([
            ("client_id", client.id),
            ("redirect_uri", client.redirectURI),
            ("response_type", "code"),
            ("scope", scope),
            ("code_challenge", pkce.challenge),
            ("code_challenge_method", "S256"),
            ("state", pkce.state),
            ("login_hint", loginHint)
        ])
        return components.url!
    }

    /// Le code renvoyé par Google à l'adresse de retour ; refus ou réponse étrangère deviennent une phrase.
    static func code(from callback: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        if let error = value("error") {
            if error == "access_denied" { throw ProviderError.server("L'accès à Google Drive n'a pas été autorisé. Reconnecte-toi pour réessayer.") }
            throw ProviderError.server("Google a refusé l'autorisation (\(error)).")
        }
        guard value("state") == expectedState, let code = value("code"), !code.isEmpty else {
            throw ProviderError.server("La réponse de Google ne correspond pas à la demande de Fil. Reconnecte-toi pour réessayer.")
        }
        return code
    }

    static func exchangeRequest(code: String, client: GoogleOAuthClient, verifier: String) -> URLRequest {
        tokenRequest([
            ("client_id", client.id),
            ("code", code),
            ("code_verifier", verifier),
            ("grant_type", "authorization_code"),
            ("redirect_uri", client.redirectURI)
        ])
    }

    static func refreshRequest(refreshToken: String, client: GoogleOAuthClient) -> URLRequest {
        tokenRequest([
            ("client_id", client.id),
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken)
        ])
    }

    private static func tokenRequest(_ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(GoogleDriveAPI.formEncoded(fields).utf8)
        return request
    }

    static func tokens(from data: Data, status: Int, now: Date = Date()) throws -> Tokens {
        struct Body: Decodable {
            let access_token: String?
            let expires_in: Double?
            let refresh_token: String?
            let error: String?
            let error_description: String?
        }
        let body = try? JSONDecoder().decode(Body.self, from: data)
        if body?.error == "invalid_grant" { throw Failure.revoked }
        guard (200..<300).contains(status), let access = body?.access_token else {
            if status >= 500 { throw ProviderError.connectionLost }
            let detail = body?.error_description ?? body?.error ?? "réponse \(status)"
            throw ProviderError.server("Google refuse l'accès : \(detail).")
        }
        return Tokens(accessToken: access, expiresAt: now.addingTimeInterval(body?.expires_in ?? 3600), refreshToken: body?.refresh_token)
    }
}

/// Ouvre la page de Google et rend l'adresse de retour. Derrière un protocole : les tests répondent à sa place.
protocol GoogleSignInPresenting: Sendable {
    func present(_ url: URL, callbackScheme: String) async throws -> URL
}

/// Jeton d'accès courant, renouvelé une seule fois à la fois même quand plusieurs fichiers partent ensemble.
actor GoogleCredentials {
    private let client: GoogleOAuthClient
    private let loginHint: String
    private let transport: any GoogleDriveTransport
    private let signIn: any GoogleSignInPresenting
    private let save: @Sendable (String) throws -> Void
    private var refreshToken: String?
    /// Obtenu par la page de Google, pas encore gardé : il ne l'est qu'une fois le compte vérifié.
    private var unsavedRefreshToken: String?
    private var access: (token: String, expiresAt: Date)?
    private var pending: Task<String, Error>?

    init(client: GoogleOAuthClient, loginHint: String, refreshToken: String?, transport: any GoogleDriveTransport, signIn: any GoogleSignInPresenting, save: @escaping @Sendable (String) throws -> Void) {
        self.client = client
        self.loginHint = loginHint
        self.refreshToken = refreshToken?.isEmpty == false ? refreshToken : nil
        self.transport = transport
        self.signIn = signIn
        self.save = save
    }

    /// À la connexion seulement : sans jeton valable, la page de Google s'ouvre.
    func prepare() async throws {
        _ = try await token(interactive: true)
    }

    /// Pendant un transfert, jamais de page qui s'ouvre : un accès retiré devient « identifiant refusé ».
    func accessToken() async throws -> String {
        try await token(interactive: false)
    }

    /// Le serveur a refusé ce jeton : le prochain appel en demande un neuf.
    func invalidate(_ token: String) {
        if access?.token == token { access = nil }
    }

    func persist() throws {
        guard let token = unsavedRefreshToken else { return }
        try save(token)
        unsavedRefreshToken = nil
    }

    /// Compte refusé après la page de Google : on oublie ce qu'elle a donné. `false` : l'accès venait du trousseau.
    @discardableResult
    func discardUnsaved() -> Bool {
        guard unsavedRefreshToken != nil else { return false }
        unsavedRefreshToken = nil
        refreshToken = nil
        access = nil
        return true
    }

    private func token(interactive: Bool) async throws -> String {
        if let access, access.expiresAt > Date().addingTimeInterval(60) { return access.token }
        if let pending { return try await pending.value }
        let task = Task { try await self.obtain(interactive: interactive) }
        pending = task
        defer { pending = nil }
        return try await task.value
    }

    private func obtain(interactive: Bool) async throws -> String {
        if let refreshToken {
            do {
                return try await store(exchange(GoogleOAuth.refreshRequest(refreshToken: refreshToken, client: client)))
            } catch GoogleOAuth.Failure.revoked {
                self.refreshToken = nil
            }
        }
        guard interactive else { throw ProviderError.authenticationFailed }
        let pkce = GoogleOAuth.PKCE()
        let callback = try await signIn.present(GoogleOAuth.authorizationURL(client: client, pkce: pkce, loginHint: loginHint), callbackScheme: client.redirectScheme)
        let code = try GoogleOAuth.code(from: callback, expectedState: pkce.state)
        let tokens = try await exchange(GoogleOAuth.exchangeRequest(code: code, client: client, verifier: pkce.verifier))
        guard let refresh = tokens.refreshToken else {
            throw ProviderError.server("Google n'a pas donné d'accès durable à Fil. Retire Fil des applications autorisées de ton compte Google, puis reconnecte-toi.")
        }
        refreshToken = refresh
        unsavedRefreshToken = refresh
        return store(tokens)
    }

    private func exchange(_ request: URLRequest) async throws -> GoogleOAuth.Tokens {
        let (data, response) = try await GoogleDriveAPI.translatingNetworkErrors { try await self.transport.send(request) }
        return try GoogleOAuth.tokens(from: data, status: response.statusCode)
    }

    private func store(_ tokens: GoogleOAuth.Tokens) -> String {
        access = (tokens.accessToken, tokens.expiresAt)
        if let renewed = tokens.refreshToken, renewed != refreshToken, unsavedRefreshToken == nil {
            // Google peut renouveler le jeton de renouvellement : le nouveau remplace l'ancien.
            refreshToken = renewed
            try? save(renewed)
        }
        return tokens.accessToken
    }
}
