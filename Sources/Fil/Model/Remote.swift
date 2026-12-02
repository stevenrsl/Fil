import Foundation

public enum RemoteProtocol: String, CaseIterable, Codable, Sendable, Identifiable {
    case ftp, ftps, sftp, webdav, kdrive, protonDrive, mega, googleDrive

    public var id: Self { self }

    public var label: String {
        switch self {
        case .ftp: "FTP"
        case .ftps: "FTPS"
        case .sftp: "SFTP"
        case .webdav: "WebDAV"
        case .kdrive: "kDrive"
        case .protonDrive: "Proton Drive"
        case .mega: "MEGA"
        case .googleDrive: "Google Drive"
        }
    }

    /// Raison lisible quand le protocole n'est pas encore branché, `nil` sinon.
    public var unavailableReason: String? {
        switch self {
        #if os(iOS)
        case .protonDrive: return "Proton Drive nécessite le CLI officiel, disponible sur macOS mais pas encore sur iPhone et iPad."
        #else
        case .protonDrive: return nil
        #endif
        #if os(iOS)
        case .mega: return "MEGA passe par MEGAcmd, l'outil officiel de MEGA, disponible sur macOS mais pas sur iPhone et iPad."
        #endif
        #if os(iOS)
        case .googleDrive: return "Google Drive arrive sur iPhone et iPad plus tard : l'autorisation par la page de Google n'y est pas encore branchée."
        #else
        case .googleDrive:
            return GoogleOAuthClient.configured == nil
                ? "Cette copie de Fil a été construite sans identifiant client Google : Google Drive n'y est pas disponible."
                : nil
        #endif
        #if os(iOS)
        // FTP passe par la libcurl de macOS et SFTP par /usr/bin/ssh : ni l'une ni l'autre n'existe sur iOS.
        case .ftp, .ftps, .sftp: return "\(label) n'est pas encore disponible sur iPhone et iPad. Sur iOS, Fil commence par WebDAV et kDrive."
        #endif
        default: return nil
        }
    }

    public var isAvailable: Bool { unavailableReason == nil }

    /// Protocole d'une nouvelle connexion : le plus courant parmi ceux que l'appareil sait parler.
    public static var preferred: RemoteProtocol {
        #if os(iOS)
        return .webdav
        #else
        return .sftp
        #endif
    }

    /// Les WebDAV passent l'adresse à la racine WebDAV ; les autres partent du dossier personnel.
    public var pathIsRoot: Bool { self == .webdav || self == .kdrive }

    /// Faux pour les comptes en ligne (Proton Drive, MEGA, Google Drive) : ni adresse ni port à saisir.
    public var hasServerAddress: Bool { self != .protonDrive && self != .mega && self != .googleDrive }

    /// Faux quand l'accès s'autorise ailleurs que dans Fil : dans le navigateur (Proton Drive, Google Drive).
    public var asksPassword: Bool { self != .protonDrive && self != .googleDrive }

    public var defaultPort: Int {
        switch self {
        case .ftp, .ftps: 21
        case .sftp: 22
        case .webdav, .kdrive: 443
        case .protonDrive, .mega, .googleDrive: 0
        }
    }
}

public struct RemoteConnection: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var `protocol`: RemoteProtocol
    public var username: String
    /// FTP, FTPS, SFTP : dossier d'arrivée, absolu ou relatif au dossier personnel (vide = dossier personnel).
    /// WebDAV, kDrive : racine WebDAV sur le serveur, au-dessus de laquelle on ne remonte pas (vide = `/`).
    public var path: String
    /// FTP seulement : l'utilisateur a refusé qu'on lui propose FTPS pour ce serveur.
    public var ftpsOfferDismissed: Bool
    /// FTPS, WebDAV, kDrive : le certificat que l'utilisateur a approuvé pour ce serveur, faute de
    /// chaîne que macOS reconnaisse (NAS, serveur personnel). Fil ne se connecte alors qu'à lui.
    public var trustedCertificate: TrustedCertificate?
    /// Épinglée en tête de la barre latérale, ouverte par ⌘1 à ⌘9.
    public var isFavorite: Bool

    public init(id: UUID = UUID(), name: String = "Nouvelle connexion", host: String = "", port: Int? = nil, protocol: RemoteProtocol = .preferred, username: String = "", path: String = "", ftpsOfferDismissed: Bool = false, trustedCertificate: TrustedCertificate? = nil, isFavorite: Bool = false) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port ?? `protocol`.defaultPort
        self.protocol = `protocol`
        self.username = username
        self.path = path
        self.ftpsOfferDismissed = ftpsOfferDismissed
        self.trustedCertificate = trustedCertificate
        self.isFavorite = isFavorite
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, host, port, `protocol`, username, path, ftpsOfferDismissed, trustedCertificate, isFavorite
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Connexion"
        host = try container.decodeIfPresent(String.self, forKey: .host) ?? ""
        `protocol` = try container.decodeIfPresent(RemoteProtocol.self, forKey: .protocol) ?? .sftp
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? `protocol`.defaultPort
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        ftpsOfferDismissed = try container.decodeIfPresent(Bool.self, forKey: .ftpsOfferDismissed) ?? false
        trustedCertificate = try container.decodeIfPresent(TrustedCertificate.self, forKey: .trustedCertificate)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
    }

    public static func defaultPort(for proto: RemoteProtocol) -> Int { proto.defaultPort }

    /// Adresse réellement contactée. Pour kDrive, un identifiant numérique seul suffit.
    public var resolvedHost: String {
        if !`protocol`.hasServerAddress { return "" }
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if `protocol` == .kdrive, !trimmed.isEmpty, trimmed.allSatisfy(\.isASCIIDigit) {
            return "\(trimmed).connect.kdrive.infomaniak.com"
        }
        return trimmed
    }

    /// Résumé d'une ligne : « SFTP · steven@exemple.fr:2222 ».
    public var summary: String {
        let host = resolvedHost
        if !`protocol`.hasServerAddress, !username.isEmpty { return "\(`protocol`.label) · \(username)" }
        guard !host.isEmpty else { return `protocol`.label }
        let user = username.isEmpty ? "" : "\(username)@"
        let port = port == `protocol`.defaultPort ? "" : ":\(port)"
        return "\(`protocol`.label) · \(user)\(host)\(port)"
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

/// Chemin distant absolu et normalisé : commence par `/`, sans `/` final, sans `.` ni `..`.
public struct RemotePath: Hashable, Sendable, CustomStringConvertible {
    public let value: String

    public init(_ raw: String) {
        var parts: [Substring] = []
        for part in raw.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(part)
            }
        }
        value = "/" + parts.joined(separator: "/")
    }

    public static let root = RemotePath("/")

    /// Un nom qu'un serveur peut donner à une seule entrée d'un dossier. `/`, NUL, `.` et `..` n'en sont pas :
    /// un listing qui en contient vient d'un serveur hostile ou cassé, et Fil n'en fait ni chemin ni fichier local.
    public static func isEntryName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    public var isRoot: Bool { value == "/" }
    public var components: [String] { value.split(separator: "/").map(String.init) }
    public var name: String { components.last ?? "/" }
    public var parent: RemotePath? { isRoot ? nil : RemotePath(components.dropLast().joined(separator: "/")) }
    public var description: String { value }

    public func appending(_ relative: String) -> RemotePath { RemotePath(value + "/" + relative) }

    /// Nom sous lequel un fichier est envoyé avant d'être renommé : `rapport.pdf` → `rapport.pdf.filpart`.
    public var partialSibling: RemotePath {
        (parent ?? .root).appending(name + ".filpart")
    }

    /// Chemins successifs de la racine jusqu'à ce chemin compris.
    public var lineage: [RemotePath] {
        var result = [RemotePath.root]
        var current = RemotePath.root
        for component in components {
            current = current.appending(component)
            result.append(current)
        }
        return result
    }

    public func hasPrefix(_ other: RemotePath) -> Bool {
        other.isRoot || value == other.value || value.hasPrefix(other.value + "/")
    }

    /// Résout un chemin saisi par l'utilisateur : absolu tel quel, relatif depuis `base`.
    public static func resolve(_ input: String, from base: RemotePath) -> RemotePath {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return base }
        if trimmed.hasPrefix("/") { return RemotePath(trimmed) }
        if trimmed == "~" { return base }
        if trimmed.hasPrefix("~/") { return base.appending(String(trimmed.dropFirst(2))) }
        return base.appending(trimmed)
    }
}

public struct RemoteFile: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case file, directory
        /// Lien symbolique dont la cible n'a pas pu être déterminée (FTP `LIST`).
        case link
    }

    public var id: String { path.value }
    public let name: String
    public let path: RemotePath
    public let kind: Kind
    public let byteCount: Int64?
    public let modifiedAt: Date?
    /// Un lien n'est jamais suivi pour supprimer ni pour parcourir : on agit sur le lien lui-même.
    public let isSymbolicLink: Bool

    public init(name: String, path: RemotePath, kind: Kind, byteCount: Int64? = nil, modifiedAt: Date? = nil, isSymbolicLink: Bool = false) {
        self.name = name
        self.path = path
        self.kind = kind
        self.byteCount = byteCount
        self.modifiedAt = modifiedAt
        self.isSymbolicLink = isSymbolicLink || kind == .link
    }

    public var isDirectory: Bool { kind == .directory }
}
