import Foundation

/// L'identité de Fil chez Google : un client OAuth de type « iOS » (PKCE, sans secret), qui sert aussi sur Mac.
/// Elle désigne l'application, pas l'utilisateur, et n'a rien de secret. Elle est fournie à la construction
/// (clé `FilGoogleClientID` de l'Info.plist, écrite par `Tools/bundle.sh`) ou, pour `swift run`, par la
/// variable d'environnement `FIL_GOOGLE_CLIENT_ID`.
public struct GoogleOAuthClient: Equatable, Sendable {
    static let suffix = ".apps.googleusercontent.com"
    static let environmentKey = "FIL_GOOGLE_CLIENT_ID"
    static let infoPlistKey = "FilGoogleClientID"

    /// `123-abc.apps.googleusercontent.com`
    public let id: String

    public init?(id raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(Self.suffix), trimmed.count > Self.suffix.count,
              !trimmed.contains(where: { $0.isWhitespace || $0 == "/" || $0 == ":" }) else { return nil }
        id = trimmed
    }

    /// `com.googleusercontent.apps.123-abc` : le seul schéma de retour que Google accepte pour ce type de client.
    public var redirectScheme: String {
        "com.googleusercontent.apps." + id.dropLast(Self.suffix.count)
    }

    public var redirectURI: String { redirectScheme + ":/oauth2redirect" }

    /// Lu à chaque appel : l'environnement d'abord (tests, `swift run`), puis le paquet.
    public static var configured: GoogleOAuthClient? {
        if let value = getenv(environmentKey) {
            return GoogleOAuthClient(id: String(cString: value))
        }
        return (Bundle.main.object(forInfoDictionaryKey: infoPlistKey) as? String).flatMap(GoogleOAuthClient.init(id:))
    }
}
