import Foundation

/// Les dossiers que kDrive place à sa racine, et ce qu'il y refuse. Par WebDAV, ce sont des dossiers comme les autres :
/// Fil les parcourt tels quels, mais ne les renomme ni ne les supprime, et explique un envoi refusé à leur niveau.
///
/// Noms gardés en anglais quelle que soit la langue du kDrive (client kDrive d'Infomaniak) : « Common documents »
/// porte les dossiers de l'organisation, « Private » l'espace personnel quand kDrive le montre comme un dossier,
/// « Shared » ce que d'autres partagent. Que WebDAV montre « Private » et « Shared » n'est pas encore vérifié.
enum KDriveLayout {
    static let commonDocuments = "Common documents"
    static let baseFolders: Set<String> = ["Private", commonDocuments, "Shared"]

    /// `serverPath` : chemin depuis la racine du kDrive, racine WebDAV de la connexion comprise.
    static func isBaseFolder(_ serverPath: RemotePath) -> Bool {
        serverPath.components.count == 1 && baseFolders.contains(serverPath.name)
    }

    /// Infomaniak demande de ne pas renommer ni déplacer ces dossiers (la synchronisation des autres appareils casse),
    /// et recrée aussitôt un dossier d'organisation supprimé.
    static func refusalToChange(_ serverPath: RemotePath) -> String? {
        guard isBaseFolder(serverPath) else { return nil }
        return "« \(serverPath.name) » est un dossier de base de kDrive : Fil ne le renomme ni ne le supprime. Les autres appareils de ton kDrive le perdraient."
    }

    /// kDrive a refusé (403) d'écrire dans `parentServerPath` : à sa racine et dans ses dossiers de base,
    /// il n'accepte que des dossiers. `nil` ailleurs, où le refus garde sa phrase habituelle.
    static func refusedWrite(in parentServerPath: RemotePath) -> String? {
        if parentServerPath.isRoot {
            return "kDrive ne prend pas de fichier à sa racine : dépose dans « \(commonDocuments) » ou dans l'un de tes dossiers."
        }
        guard isBaseFolder(parentServerPath) else { return nil }
        return "kDrive ne prend pas de fichier directement dans « \(parentServerPath.name) » : crée d'abord un dossier dedans, ou dépose dans l'un de ses dossiers."
    }
}
