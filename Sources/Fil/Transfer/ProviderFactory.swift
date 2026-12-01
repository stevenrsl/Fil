import Foundation

enum ProviderFactory {
    /// `password` sert à FTP, WebDAV et MEGA ; pour Google Drive, c'est le jeton de renouvellement. SFTP le relit lui-même dans le Keychain via `SSH_ASKPASS`.
    static func make(for connection: RemoteConnection, password: String) -> any RemoteFileProvider {
        switch connection.protocol {
        #if os(macOS)
        case .ftp, .ftps:
            return FTPProvider(connection: connection, password: password)
        case .sftp:
            return SFTPProvider(connection: connection)
        #else
        // Sur iOS, ni libcurl ni ssh : `RemoteProtocol.unavailableReason` le dit avant d'arriver ici.
        case .ftp, .ftps, .sftp:
            return PlannedProvider(connection: connection)
        #endif
        case .webdav, .kdrive:
            return WebDAVProvider(connection: connection, password: password)
        case .protonDrive:
            #if os(macOS)
            return ProtonDriveProvider(connection: connection)
            #else
            return PlannedProvider(connection: connection)
            #endif
        case .mega:
            #if os(macOS)
            return MegaProvider(connection: connection, password: password)
            #else
            return PlannedProvider(connection: connection)
            #endif
        case .googleDrive:
            // `password` est ici le jeton de renouvellement gardé dans le trousseau, vide avant la première autorisation.
            #if os(macOS)
            if let client = GoogleOAuthClient.configured {
                let id = connection.id, label = connection.name
                return GoogleDriveProvider(connection: connection, client: client, refreshToken: password, signIn: WebAuthenticationSignIn()) { token in
                    try KeychainStore().save(password: token, for: id, label: label)
                }
            }
            #endif
            return PlannedProvider(connection: connection)
        }
    }
}
